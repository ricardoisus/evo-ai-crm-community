# Ritmo humano das respostas do agente nativo (Incon, Social Selling do Instagram, 10/12/2026).
#
# Mesmo mecanismo da Verônica (services/vetorial-agente, runtime.py): antes de cada mensagem, "digitando" por um tempo
# proporcional ao tamanho do texto (1500 caracteres por minuto), com teto de 6 s na primeira parte e 12 s nas seguintes;
# a resposta pode sair em mais de uma mensagem.
#
# Onde entra: o Bot Runtime (evoapicloud/evo-bot-runtime, imagem oficial) já faz o agrupamento das mensagens quebradas
# (debounce que reinicia a cada nova mensagem; agent.config.message_wait_time -> agent_bots.debounce_time) e devolve a
# resposta inteira por POST /webhooks/bot_runtime/postback/:display_id. Com o ritmo ligado no vínculo canal↔agente, o
# postback não cria a mensagem na hora: quebra a resposta nas linhas "---" que o agente escreve entre mensagens e entrega
# as partes por AgentBots::PacedReplyJob, uma a uma, com o indicador "digitando" do Instagram antes de cada uma.
#
# Configuração: agent_bot_inboxes.reply_pacing = {
#   'enabled' => true,
#   'typing_cpm' => 1500,          # caracteres por minuto de "digitação"
#   'min_seconds' => 2,            # mínimo por parte
#   'first_cap_seconds' => 6,      # teto da primeira parte (a pessoa já esperou o agrupamento e o modelo)
#   'next_cap_seconds' => 12,      # teto das partes seguintes
#   'max_parts' => 3,              # partes além disso voltam para a última
#   'typing_indicator' => true,    # sender_action typing_on (Instagram); falha é ignorada
#   'after_media_seconds' => 18    # espera mínima depois de uma parte com [imagem: ...]: a Meta busca a imagem pela URL
#                                  # e a entrega 10-15 s depois; sem a espera, a parte seguinte chega antes e a imagem
#                                  # atrasada esconde os botões de resposta rápida (Instagram só os mostra na última)
# }
# {} ou enabled=false: comportamento original (mensagem criada na hora, sem quebra).
class AgentBots::ReplyPacing
  SEPARATOR = /^[ \t]*-{3,}[ \t]*$/
  SENTENCE_END = /[.!?…:)"'»\]]\s*\z|\p{Emoji_Presentation}\s*\z|\p{Extended_Pictographic}\s*\z/
  DEFAULTS = {
    'typing_cpm' => 1500, 'min_seconds' => 2, 'first_cap_seconds' => 6, 'next_cap_seconds' => 12,
    'max_parts' => 3, 'typing_indicator' => true, 'after_media_seconds' => 18
  }.freeze
  MEDIA_MARKER = /^\s*\[imagem:/i

  attr_reader :config

  def self.for(conversation)
    abi = conversation&.inbox&.agent_bot_inbox
    raw = abi.respond_to?(:reply_pacing) ? abi.reply_pacing.to_h.stringify_keys : {}
    new(raw)
  end

  def initialize(raw)
    @config = DEFAULTS.merge(raw.to_h.stringify_keys)
  end

  def enabled?
    ActiveModel::Type::Boolean.new.cast(config['enabled']) == true
  end

  # Partes da resposta. Só quebra nas linhas "---" do agente; nunca no meio de frase: se um pedaço não termina em
  # pontuação de fim de frase (ou emoji) e o seguinte começa em minúscula, eles voltam a ser uma mensagem só.
  def split(content)
    pieces = content.to_s.split(SEPARATOR).map(&:strip).reject(&:blank?)
    return pieces if pieces.size <= 1

    parts = []
    pieces.each do |piece|
      if parts.any? && !parts.last.match?(SENTENCE_END) && piece.match?(/\A\p{Ll}/)
        parts[-1] = "#{parts.last} #{piece}"
      else
        parts << piece
      end
    end
    max = [config['max_parts'].to_i, 1].max
    parts = parts.first(max - 1) + [parts.drop(max - 1).join("\n\n")] if parts.size > max
    parts
  end

  def typing_seconds(text, index)
    cpm = [config['typing_cpm'].to_f, 1].max
    cap = (index.zero? ? config['first_cap_seconds'] : config['next_cap_seconds']).to_f
    raw = text.to_s.length * 60.0 / cpm
    raw.clamp([config['min_seconds'].to_f, 0].max, [cap, config['min_seconds'].to_f].max).round(2)
  end

  # Espera antes da parte `index`: a digitação, ou mais, se a parte anterior levou imagem.
  def seconds_before(parts, index)
    typing = typing_seconds(parts[index], index)
    return typing unless index.positive? && parts[index - 1].to_s.match?(MEDIA_MARKER)

    [typing, config['after_media_seconds'].to_f].max
  end

  def typing_indicator?
    ActiveModel::Type::Boolean.new.cast(config['typing_indicator']) != false
  end

  # "digitando..." no Direct (Instagram API with Instagram Login, sender_action typing_on no mesmo /messages do envio;
  # só aparece para quem está com o app aberto). Qualquer falha é ignorada: o texto sai do mesmo jeito.
  def send_typing(conversation)
    return false unless typing_indicator?

    inbox = conversation.inbox
    channel = inbox&.channel
    return false unless channel.is_a?(Channel::Instagram) && channel.access_token.present?
    return false if Instagram::AmhSafety.blocked_inbox?(inbox)

    recipient = conversation.contact&.get_source_id(inbox.id)
    return false if recipient.blank?

    response = HTTParty.post("#{MetaBaseUrl.for(:instagram)}/#{channel.instagram_id.presence || 'me'}/messages",
                             body: { recipient: { id: recipient }, sender_action: 'typing_on' },
                             query: { access_token: channel.access_token }, timeout: 5)
    response.success?
  rescue StandardError => e
    Rails.logger.info("[ReplyPacing] typing_on falhou #{e.class.name}")
    false
  end
end
