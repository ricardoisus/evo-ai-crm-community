# Transcreve o áudio recebido (chave do agente do canal) e só então entrega a mensagem ao
# agente, com a transcrição como conteúdo. Se não der para transcrever, entrega como antes.
class AgentBots::TranscribeAudioAndDispatchJob < ApplicationJob
  queue_as :high

  retry_on AgentBots::AudioTranscriptionService::FileNotReady, wait: 3.seconds, attempts: 5 do |job, _error|
    job.dispatch_without_transcription
  end

  def perform(agent_bot_id, message_id, event_name = 'message_created')
    @agent_bot_id = agent_bot_id
    @message_id = message_id
    @event_name = event_name
    return unless message && agent_bot

    transcriptions = AgentBots::AudioTranscriptionService.new(message: message, agent_bot: agent_bot).perform
    content = AgentBots::AudioTranscriptionService.compose_content(message.content, transcriptions)
    Rails.logger.info "[AgentBot Transcription] message=#{message.id} transcricoes=#{transcriptions.size}"
    dispatch(content.presence || message.content)
  end

  def dispatch_without_transcription
    @agent_bot_id, @message_id, @event_name = arguments
    return unless message && agent_bot

    Rails.logger.warn "[AgentBot Transcription] message=#{message.id} arquivo indisponível; entregando sem transcrição"
    dispatch(message.content)
  end

  private

  def message
    @message ||= Message.find_by(id: @message_id)
  end

  def agent_bot
    @agent_bot ||= AgentBot.find_by(id: @agent_bot_id)
  end

  def dispatch(content)
    payload = message.webhook_data.merge(event: @event_name || 'message_created', content: content)
    AgentBotListener.instance.dispatch_bot_payload(agent_bot, payload)
  end
end
