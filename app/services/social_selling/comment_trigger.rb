# Comentário "venda/vendas" -> resposta privada com botão -> diagnóstico pelo Direct (Incon, aprovado por Ricardo em
# 10/12/2026; especificação em Incon/implementacao/instagram/fluxo-comentario-vendas-diagnostico-2026-12-10.md).
#
# Peças reaproveitadas do motor de comentários da AMH (Instagram::AmhIngress / AmhPrivateReply / AmhPublicReply), sem
# tocar nele: leitura do campo `comments` do webhook, palavra inteira, transporte `recipient.comment_id` da resposta
# privada e idempotência por comentário (aqui, índice único inbox_id + comment_id).
#
# Caminho:
#   1. Webhooks::InstagramEventsJob recebe entry.changes (field comments) -> .ingest(entry): só caixas com
#      social_selling_settings.config['comment_trigger_enabled'] = true (DESLIGADO por padrão); casa a palavra
#      (sem maiúscula/acento, palavra inteira: "vendas!!" vale, "vendedora" não) e grava SocialSellingCommentEvent.
#   2. SocialSelling::CommentReplyJob -> #reply!: ignora a própria conta, contas excluídas, o mesmo perfil de novo,
#      quem já tem conversa (conversa_existente) ou lead enviado, e comentário com mais de 7 dias (a Meta recusa).
#      Manda UMA resposta privada com o botão postback (a Meta só permite uma mensagem até a pessoa responder) e,
#      se ligada, uma resposta pública sorteada no comentário. Resultado incerto nunca é repetido.
#   3. O toque no botão (postback ssdiag:<evento>) -> .postback: grava na conversa o convite (como saída, para o agente
#      ver na sessão) e o toque (como entrada, que aciona o agente), e marca a conversa em modo diagnóstico
#      (conversations.additional_attributes['social_diagnostico']). Daí em diante o agente conduz (SocialSelling::Diagnostic).
class SocialSelling::CommentTrigger
  COMMENT_FIELD = 'comments'.freeze
  PAYLOAD_PREFIX = 'ssdiag:'.freeze
  GRAPH = 'https://graph.instagram.com/v23.0'.freeze
  BRAND_WORDS = %w[store loja joias joia semijoias semijoia acessorios oficial moda boutique atelie studio shop
                   brand official bijus bijuterias pratas prata ouro folheados folheado acessorio modas
                   cosmeticos lingerie].freeze

  # ---------- 1. entrada pelo webhook ----------
  def self.ingest(entry)
    entry = entry.to_h.with_indifferent_access
    events = Array(entry[:changes]).filter_map do |change|
      next unless change.is_a?(Hash) && change[:field] == COMMENT_FIELD

      new(entry[:id].to_s).ingest_comment(change[:value].to_h.with_indifferent_access, entry[:time])
    end
    events.last
  rescue StandardError => e
    Rails.logger.warn("[CommentTrigger] ingest falhou #{e.class.name}")
  end

  # Palavra inteira, sem diferenciar maiúscula/minúscula nem acento.
  def self.match?(text, keywords)
    normalized = normalize(text)
    Array(keywords).map { |k| normalize(k).strip }.compact_blank.any? do |k|
      normalized.match?(/(?<![[:alnum:]_])#{Regexp.escape(k)}(?![[:alnum:]_])/)
    end
  end

  def self.normalize(text)
    text.to_s.unicode_normalize(:nfd).gsub(/\p{M}/, '').downcase
  end

  def self.postback_payload(messaging)
    value = messaging.dig(:postback, :payload) || messaging.dig(:message, :quick_reply, :payload)
    value if value.is_a?(String) && value.start_with?(PAYLOAD_PREFIX)
  end

  # Primeiro nome de pessoa a partir do nome do perfil; nil para nome de marca ("Joias da Ana Store").
  def self.first_name(name)
    words = name.to_s.strip.split(/\s+/)
    return if words.empty? || words.size > 4

    normalized = words.map { |w| normalize(w).gsub(/[^a-z]/, '') }
    return if normalized.any? { |w| BRAND_WORDS.include?(w) }

    first = words.first
    return unless first.match?(/\A\p{L}{2,15}\z/)

    first.capitalize
  end

  def initialize(instagram_id)
    @instagram_id = instagram_id
  end

  def channel
    @channel ||= Channel::Instagram.find_by(instagram_id: @instagram_id) if @instagram_id.present?
  end

  def inbox
    @inbox ||= channel && Inbox.find_by(channel: channel)
  end

  def setting
    @setting ||= inbox && SocialSellingSetting.find_by(inbox_id: inbox.id)
  end

  def enabled?
    !amh_inbox? && setting.present? && setting[:comment_trigger_enabled] == true
  end

  def amh_inbox?
    Instagram::AmhConnection.managed_account?(@instagram_id) || Instagram::AmhSafety.blocked_inbox?(inbox)
  end

  # Com `comment_only_usernames` preenchida (fase de teste), só essas contas passam; vazia = todos.
  def allowed_username?(username)
    only = setting.comment_only_usernames
    only.empty? || (username.present? && only.include?(username))
  end

  def ingest_comment(value, webhook_time)
    return unless enabled?

    from = value[:from].to_h.with_indifferent_access
    comment_id = value[:id].to_s
    return if comment_id.blank? || from[:id].blank? || value[:is_spam] == true
    return if from[:id].to_s == @instagram_id # comentário/resposta da própria conta
    return unless self.class.match?(value[:text], setting[:comment_keywords])
    return unless allowed_username?(SocialSellingProspect.normalize(from[:username]))

    event = SocialSellingCommentEvent.create_or_find_by!(inbox_id: inbox.id, comment_id: comment_id) do |e|
      e.igsid = from[:id].to_s
      e.username = SocialSellingProspect.normalize(from[:username]).presence
      e.media_id = value.dig(:media, :id).to_s.presence
      e.ad_id = value[:ad_id].to_s.presence
      e.parent_id = value[:parent_id].to_s.presence
      e.text = value[:text].to_s.first(2200)
      seconds = Integer(value[:timestamp].presence || webhook_time, exception: false)
      seconds /= 1000 if seconds && seconds >= 1_000_000_000_000
      e.commented_at = seconds ? Time.at(seconds) : Time.current
    end
    SocialSelling::CommentReplyJob.perform_later(event.id) if event.status == 'recebido' && event.previously_new_record?
    event
  end

  # ---------- 2. resposta privada e pública ----------
  def self.reply!(event_id)
    event = SocialSellingCommentEvent.find_by(id: event_id)
    return unless event

    new(event.inbox.channel.instagram_id).reply!(event)
  end

  def reply!(event)
    return event unless setting

    # Jobs distintos do mesmo perfil precisam enxergar a reserva anterior já confirmada no banco.
    claimed = setting.with_lock do
      claim(event)
    end
    return event unless claimed

    result = send_private_reply(event)
    event.with_lock do
      case result[:state]
      when 'accepted'
        event.update!(status: event.started_at? ? 'iniciado' : 'enviado', reason: 'provider_accepted',
                      private_reply_message_id: result[:message_id], private_reply_at: Time.current)
      when 'failed'
        event.update!(status: 'falhou', reason: result[:reason]) unless event.started_at?
      else
        event.update!(status: 'incerto', reason: result[:reason]) unless event.started_at?
      end
    end
    public_reply!(event) if result[:state] == 'accepted'
    event
  end

  def claim(event)
    event.with_lock do
      next unless event.status == 'recebido'

      reason = skip_reason(event)
      if reason
        event.update!(status: 'ignorado', reason: reason)
      else
        event.update!(status: 'enviando', reason: nil)
      end
      reason.nil?
    end
  end

  def skip_reason(event)
    return 'desligado' unless enabled?
    return 'propria_conta' if event.igsid == @instagram_id
    return 'fora_da_lista_de_teste' unless allowed_username?(event.username)
    return 'conta_excluida' if event.username.present? && setting.excluded_usernames.include?(event.username)
    return 'fora_do_prazo' if event.commented_at && event.commented_at < SocialSellingCommentEvent::PRIVATE_REPLY_WINDOW.ago
    return 'repetido' if SocialSellingCommentEvent.where(inbox_id: event.inbox_id, igsid: event.igsid,
                                                         status: SocialSellingCommentEvent::REPLIED)
                                                  .where.not(id: event.id).exists?
    # Conta da lista de teste já tem histórico com a caixa; no teste ela passa mesmo assim (a repetição continua barrada).
    return nil if setting.comment_only_usernames.include?(event.username)

    existing_reason(event)
  end

  def existing_reason(event)
    prospect = event.username && SocialSellingProspect.find_by(inbox_id: inbox.id, username: event.username)
    return 'lead_enviado' if prospect&.status == 'ganho'
    return 'conversa_existente' if prospect && (prospect.approached_at? ||
                                               %w[conversa_existente abordado respondeu verificando_envio].include?(prospect.status))
    return 'conversa_existente' if event.username && SocialSellingDirectThread.exists?(inbox_id: inbox.id, username: event.username)

    contact_ids = [
      inbox.contact_inboxes.find_by(source_id: event.igsid)&.contact_id,
      prospect&.contact_id,
      (event.username && SocialSelling::Sender.find_contact(inbox, event.username)&.id)
    ].compact
    conversations = inbox.conversations.where(contact_id: contact_ids)
    conversations = conversations.or(inbox.conversations.where(id: prospect.conversation_id)) if prospect&.conversation_id
    return 'lead_enviado' if conversations.where("additional_attributes->'social_lead'->>'status' <> ''").exists?

    if Message.where(conversation_id: conversations.select(:id), private: false, message_type: %i[incoming outgoing]).exists?
      'conversa_existente'
    end
  end

  def private_reply_text(event)
    name = self.class.first_name(profile_name(event.igsid))
    SocialSelling::PlainText.clean(setting[:comment_private_reply].to_s.gsub('{nome}', name ? ", #{name}" : ''))
  end

  def send_private_reply(event)
    message = { attachment: { type: 'template', payload: {
      template_type: 'button', text: private_reply_text(event).first(640),
      buttons: [{ type: 'postback', title: setting[:comment_button_title].to_s.strip.first(20), payload: event.postback_payload }]
    } } }
    event.update_columns(private_reply_text: message.dig(:attachment, :payload, :text))
    post_message(recipient: { comment_id: event.comment_id }, message: message)
  end

  # Nome do perfil para o "Oi, {nome}!". A Meta pode recusar ler o perfil de quem ainda não escreveu: então fica sem nome.
  def profile_name(igsid)
    response = HTTParty.get("#{GRAPH}/#{igsid}", query: { fields: 'name', access_token: channel.access_token }, timeout: 8)
    response.success? && response.parsed_response.is_a?(Hash) ? response.parsed_response['name'] : nil
  rescue StandardError
    nil
  end

  def post_message(recipient:, message:)
    response = HTTParty.post("#{GRAPH}/#{channel.instagram_id}/messages",
                             headers: { 'Authorization' => "Bearer #{channel.access_token}", 'Content-Type' => 'application/json' },
                             body: JSON.generate(recipient: recipient, message: message), timeout: 20)
    body = response.parsed_response
    if response.success? && body.is_a?(Hash) && body['message_id'].present?
      { state: 'accepted', message_id: body['message_id'] }
    elsif response.code.to_i >= 500 || response.success?
      { state: 'uncertain', reason: 'provider_result_unknown' }
    else
      code = body.is_a?(Hash) ? body.dig('error', 'code') : nil
      { state: 'failed', reason: "provider_#{response.code}#{"_#{code}" if code}" }
    end
  rescue StandardError
    { state: 'uncertain', reason: 'transport_result_unknown' }
  end

  def public_reply!(event)
    return unless setting[:comment_public_reply_enabled] == true

    variants = Array(setting[:comment_public_replies]).map(&:to_s).compact_blank
    return if variants.empty?

    text = variants.sample
    response = HTTParty.post("#{GRAPH}/#{event.comment_id}/replies",
                             headers: { 'Authorization' => "Bearer #{channel.access_token}" },
                             body: { message: text }, timeout: 20)
    state = response.success? ? 'enviado' : "falhou_#{response.code}"
    event.update!(public_reply_state: state, public_reply_text: text)
  rescue StandardError
    event.update!(public_reply_state: 'incerto', public_reply_text: text)
  end

  # ---------- 3. toque no botão ----------
  # true = o evento era do diagnóstico (tratado ou descartado); false = não é deste fluxo.
  def self.postback(messaging, channel)
    payload = postback_payload(messaging)
    return false if payload.nil?
    return true if messaging.dig(:message, :is_echo).present?

    event = SocialSellingCommentEvent.find_by(id: payload.delete_prefix(PAYLOAD_PREFIX))
    return true unless event && channel.is_a?(Channel::Instagram) && event.inbox.channel == channel
    return true unless event.igsid == messaging.dig(:sender, :id).to_s
    return true unless channel.instagram_id == messaging.dig(:recipient, :id).to_s

    new(channel.instagram_id).start!(event, messaging)
    true
  rescue StandardError => e
    Rails.logger.warn("[CommentTrigger] postback falhou #{e.class.name}")
    true
  end

  def start!(event, messaging)
    return if amh_inbox?

    event.with_lock do
      # O toque prova o recebimento mesmo se a resposta HTTP ficou incerta ou ainda está em trânsito.
      next unless %w[enviando enviado incerto].include?(event.status) && event.private_reply_text.present?

      mid = messaging.dig(:postback, :mid).presence || messaging.dig(:message, :mid).presence || "ssdiag-tap-#{event.id}"
      record_invitation(event)
      title = messaging.dig(:postback, :title).presence || messaging.dig(:message, :text).presence ||
              setting&.[](:comment_button_title) || SocialSellingSetting::DEFAULTS['comment_button_title']
      ts = messaging[:timestamp].presence || (Time.current.to_f * 1000).to_i
      incoming = { sender: { id: event.igsid }, recipient: { id: channel.instagram_id }, timestamp: ts,
                   message: { mid: mid, text: title } }.with_indifferent_access
      message = Instagram::MessageText.new(incoming, channel).perform
      message = inbox.messages.find_by(source_id: mid) unless message.is_a?(Message)
      next unless message&.incoming?

      conversation = message.conversation
      SocialSelling::Diagnostic.start!(conversation, event)
      event.update!(status: 'iniciado', started_at: Time.current, conversation_id: conversation.id)
    end
  end

  # Grava o convite como mensagem de saída antes do toque, para o agente vê-lo na sessão. Se o eco da Meta já criou a
  # mensagem (mesmo message_id), nada a fazer. source_id preenchido: o Evo não reenvia.
  def record_invitation(event)
    mid = event.private_reply_message_id.presence || "ssdiag-invite-#{event.id}"
    return if inbox.messages.exists?(source_id: mid)

    ts = ((event.private_reply_at || Time.current).to_f * 1000).to_i
    echo = { sender: { id: channel.instagram_id }, recipient: { id: event.igsid }, timestamp: ts,
             message: { mid: mid, text: event.private_reply_text, is_echo: true } }.with_indifferent_access
    Instagram::MessageText.new(echo, channel).perform
  end
end
