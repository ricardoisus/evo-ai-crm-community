# Transcreve os áudios recebidos de uma mensagem com a chave do PRÓPRIO agente do canal.
#
# O CRM não guarda nem usa chave de transcrição: envia o arquivo ao processor
# (POST <outgoing_url>/vetorial/transcribe, header X-API-Key do agente), que decifra a
# chave cadastrada no agente e chama a OpenAI. Só é usado quando o vínculo canal↔agente
# tem `audio_transcription_enabled` (ver AgentBotInbox#audio_transcription_active?).
#
# Resultado: lista de textos (um por áudio transcrito), também gravados em
# attachment.meta['transcribed_text'] para a tela mostrar. Qualquer falha vira lista vazia
# (o fluxo segue como antes, sem erro), exceto arquivo ainda não disponível, que levanta
# FileNotReady para o job tentar de novo.
class AgentBots::AudioTranscriptionService
  class FileNotReady < StandardError; end

  OPEN_TIMEOUT = 10
  READ_TIMEOUT = 90

  def initialize(message:, agent_bot:)
    @message = message
    @agent_bot = agent_bot
  end

  def perform
    audio_attachments.filter_map { |attachment| transcription_for(attachment) }
  end

  # Conteúdo que o agente recebe: o texto digitado (se houver) mais as transcrições.
  def self.compose_content(original, transcriptions)
    parts = [original.to_s.strip.presence]
    parts += transcriptions.map { |text| "[Áudio transcrito] #{text}" }
    parts.compact.join("\n\n")
  end

  private

  attr_reader :message, :agent_bot

  def audio_attachments
    message.attachments.select(&:audio?)
  end

  def transcription_for(attachment)
    existing = attachment.meta&.[]('transcribed_text')
    return existing if existing.present?

    raise FileNotReady, "attachment #{attachment.id} sem arquivo" unless attachment.file.attached?

    text = request_transcription(attachment)
    return nil if text.blank?

    attachment.meta = (attachment.meta || {}).merge('transcribed_text' => text, 'transcription_source' => 'agent')
    attachment.save!
    broadcast_update
    text
  rescue FileNotReady
    raise
  rescue ActiveStorage::FileNotFoundError
    raise FileNotReady, "attachment #{attachment.id} ainda não está no storage"
  rescue StandardError => e
    Rails.logger.warn "[AgentBot Transcription] attachment=#{attachment.id} falhou: #{e.class}: #{e.message}"
    nil
  end

  def request_transcription(attachment)
    uri = URI("#{agent_bot.outgoing_url.to_s.chomp('/')}/vetorial/transcribe")
    data = attachment.file.download
    filename = attachment.file.filename.to_s.presence || "audio.#{attachment.extension.presence || 'ogg'}"
    content_type = attachment.file.content_type.presence || 'application/octet-stream'

    form = [['file', StringIO.new(data), { filename: filename, content_type: content_type }]]
    form << ['language', language] if language.present?

    request = Net::HTTP::Post.new(uri)
    request['X-API-Key'] = agent_bot.api_key.to_s
    request.set_form(form, 'multipart/form-data')

    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                                   open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
      http.request(request)
    end

    unless response.is_a?(Net::HTTPSuccess)
      Rails.logger.warn "[AgentBot Transcription] attachment=#{attachment.id} processor #{response.code}: #{response.body.to_s[0, 200]}"
      return nil
    end

    JSON.parse(response.body)['text'].to_s.strip.presence
  end

  def language
    locale = message.inbox&.account&.locale.presence || GlobalConfigService.load('DEFAULT_LOCALE', nil)
    locale.to_s.split(/[_-]/).first.presence
  rescue StandardError
    nil
  end

  # Atualiza a tela (ActionCable) sem redisparar MESSAGE_UPDATED para os outros
  # listeners: o agente não pode receber o mesmo áudio duas vezes.
  def broadcast_update
    message.reload.association(:attachments).reset
    event = Events::Base.new(Events::Types::MESSAGE_UPDATED, Time.zone.now,
                             message: message, previous_changes: { 'attachments' => [] })
    ActionCableListener.instance.message_updated(event)
  rescue StandardError => e
    Rails.logger.warn "[AgentBot Transcription] broadcast falhou: #{e.message}"
  end
end
