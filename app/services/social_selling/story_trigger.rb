# Resposta "venda/vendas" a um Story (ou anúncio no Story) -> mesmo diagnóstico do comentário (Incon, 13/12/2026).
#
# Quem responde ao Story já abriu a janela de 24 h: não há resposta privada nem botão. A mensagem entra como DM comum
# (content_attributes com story_id/story_url) e o agente a tratava como conversa genérica, sem o diagnóstico do
# Form2026_017. Aqui a conversa é marcada em modo diagnóstico ANTES de o agente processar (SocialSellingListener roda
# no SyncDispatcher, antes do AgentBotListener), e o fluxo segue igual ao do comentário (botões, imagens, lembrete,
# lead com origem Form2026_021). DESLIGADO por padrão: social_selling_settings.config.story_trigger_enabled.
#
# Decisão de Ricardo (14/12/2026): comentar/responder "vendas" reinicia a sequência mesmo para quem já tinha conversa ou
# triagem. Só não reinicia o que a automação não conseguiria atender: diagnóstico em andamento (menos de 24 h), lead já
# cadastrado (a IA é desligada e o enviar_lead recusa um segundo cadastro) e conversa com a IA desativada (a equipe assumiu).
#
# Reaproveita do comentário: palavras (comment_keywords), lista de teste (comment_only_usernames), contas excluídas e o
# SocialSellingCommentEvent (comment_id "story:<id da mensagem>") como idempotência e bloqueio de nova abordagem.
class SocialSelling::StoryTrigger
  ID_PREFIX = 'story:'.freeze
  # Só resposta curta ("Vendas", "quero vendas"). Frase longa que cita a palavra ("preciso aumentar minhas vendas, quero fazer
  # esse movimento com vocês") é conversa de verdade: segue com o agente normal, sem reiniciar a sequência (Ricardo, 14/12/2026).
  MAX_WORDS = 3

  def self.observe(message)
    new(message).perform
  end

  def initialize(message)
    @message = message
  end

  # => SocialSellingCommentEvent criado, ou nil quando a mensagem não é deste fluxo.
  def perform
    return unless eligible?

    conversation.with_lock do
      # Evento e diagnóstico na mesma transação: falha na segunda gravação desfaz a primeira, e o reprocesso da mesma
      # mensagem repete tudo (um evento "iniciado" sem diagnóstico bloquearia o convite do comentário).
      event = SocialSellingCommentEvent.find_by(inbox_id: inbox.id, comment_id: event_key)
      return event if event && SocialSelling::Diagnostic.active?(conversation.reload)

      event ||= SocialSellingCommentEvent.create!(event_attributes)
      SocialSelling::Diagnostic.start!(conversation, event, source: 'story', restart: true, story_url: story_url)
      event
    end
  end

  private

  def conversation
    @message.conversation
  end

  def inbox
    @message.inbox
  end

  def setting
    @setting ||= SocialSellingSetting.find_by(inbox_id: inbox.id)
  end

  def contact
    conversation&.contact
  end

  def username
    SocialSellingProspect.normalize(contact&.additional_attributes.to_h['social_instagram_user_name'])
  end

  def igsid
    @igsid ||= inbox.contact_inboxes.find_by(contact_id: contact&.id)&.source_id.to_s
  end

  def story_reply?
    attrs = @message.content_attributes.to_h
    attrs.key?('story_id') || attrs['story_url'].present?
  end

  # Só identificador entra em media_id (vira publicacao_id no lead); a URL da mídia vai à parte, em story_url.
  def story_id
    @message.content_attributes.to_h['story_id'].presence&.to_s
  end

  def story_url
    @message.content_attributes.to_h['story_url'].presence
  end

  def event_key
    "#{ID_PREFIX}#{@message.id}"
  end

  def event_attributes
    { inbox_id: inbox.id, comment_id: event_key, igsid: igsid, username: username.presence, media_id: story_id,
      text: @message.content.to_s.first(2200), status: 'iniciado', reason: 'resposta_ao_story',
      commented_at: @message.created_at, started_at: Time.current, conversation_id: conversation.id }
  end

  def eligible?
    return false unless @message&.incoming? && !@message.private? && inbox&.channel_type == 'Channel::Instagram'
    return false unless setting && setting[:story_trigger_enabled] == true && conversation && contact
    return false unless story_reply? && short_keyword_reply?
    return false if igsid.blank? || reserved_inbox? || !allowed_username?

    restartable?
  end

  def short_keyword_reply?
    text = @message.content.to_s
    SocialSelling::CommentTrigger.match?(text, setting[:comment_keywords]) &&
      SocialSelling::CommentTrigger.normalize(text).scan(/[[:alnum:]]+/).size <= MAX_WORDS
  end

  def reserved_inbox?
    Instagram::AmhSafety.blocked_inbox?(inbox)
  end

  def allowed_username?
    return false if username.present? && setting.excluded_usernames.include?(username)

    only = setting.comment_only_usernames
    only.empty? || (username.present? && only.include?(username))
  end

  # Quem já conversou, foi abordado ou fez triagem antes pode recomeçar. Fica de fora só o que a automação não atende.
  def restartable?
    return true if setting.comment_only_usernames.include?(username) # conta de teste: sempre

    return false if SocialSelling::LeadHandoff.state(conversation)['status'].present? # lead cadastrado (IA desligada)
    return false if conversation.label_list.include?('ia-desativada') # a equipe assumiu
    return false if in_progress?

    prospect = username.present? && SocialSellingProspect.find_by(inbox_id: inbox.id, username: username)
    prospect.blank? || prospect.status != 'ganho'
  end

  # Diagnóstico em andamento (começou há menos de 24 h): outro "Vendas" no meio da sequência não zera as respostas.
  def in_progress?
    started = SocialSelling::Diagnostic.state(conversation)['started_at']
    started.present? && Time.zone.parse(started.to_s) > 24.hours.ago
  end
end
