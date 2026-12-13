# Resposta "venda/vendas" a um Story (ou anúncio no Story) -> mesmo diagnóstico do comentário (Incon, 13/12/2026).
#
# Quem responde ao Story já abriu a janela de 24 h: não há resposta privada nem botão. A mensagem entra como DM comum
# (content_attributes com story_id/story_url) e o agente a tratava como conversa genérica, sem o diagnóstico do
# Form2026_017. Aqui a conversa é marcada em modo diagnóstico ANTES de o agente processar (SocialSellingListener roda
# no SyncDispatcher, antes do AgentBotListener), e o fluxo segue igual ao do comentário (botões, imagens, lembrete,
# lead com origem Form2026_021). DESLIGADO por padrão: social_selling_settings.config.story_trigger_enabled.
#
# Reaproveita do comentário: palavras (comment_keywords), lista de teste (comment_only_usernames), contas excluídas e o
# SocialSellingCommentEvent (comment_id "story:<id da mensagem>") como idempotência e bloqueio de nova abordagem.
class SocialSelling::StoryTrigger
  ID_PREFIX = 'story:'.freeze

  def self.observe(message)
    new(message).perform
  end

  def initialize(message)
    @message = message
  end

  # => SocialSellingCommentEvent criado, ou nil quando a mensagem não é deste fluxo.
  def perform
    return unless eligible?

    event = SocialSellingCommentEvent.create_or_find_by!(inbox_id: inbox.id, comment_id: "#{ID_PREFIX}#{@message.id}") do |e|
      e.igsid = igsid
      e.username = username.presence
      e.media_id = story_ref
      e.text = @message.content.to_s.first(2200)
      e.status = 'iniciado'
      e.reason = 'resposta_ao_story'
      e.commented_at = @message.created_at
      e.started_at = Time.current
      e.conversation_id = conversation.id
    end
    SocialSelling::Diagnostic.start!(conversation, event, source: 'story') if event.previously_new_record?
    event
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

  def story_ref
    attrs = @message.content_attributes.to_h
    attrs['story_id'].presence || attrs['story_url'].presence
  end

  def eligible?
    return false unless @message&.incoming? && !@message.private? && inbox&.channel_type == 'Channel::Instagram'
    return false unless setting && setting[:story_trigger_enabled] == true && conversation && contact
    return false unless story_reply? && SocialSelling::CommentTrigger.match?(@message.content, setting[:comment_keywords])
    return false if igsid.blank? || SocialSelling::Diagnostic.active?(conversation)
    return false if reserved_inbox?
    return false unless allowed_username?

    first_contact?
  end

  def reserved_inbox?
    Instagram::AmhSafety.blocked_inbox?(inbox)
  end

  def allowed_username?
    return false if username.present? && setting.excluded_usernames.include?(username)

    only = setting.comment_only_usernames
    only.empty? || (username.present? && only.include?(username))
  end

  # Só a primeira conversa da pessoa com a conta: quem já foi abordado, já respondeu, já foi convidado pelo comentário
  # ou já virou lead segue o fluxo normal (a conta de teste da lista passa, como no comentário).
  def first_contact?
    return true if setting.comment_only_usernames.include?(username)

    return false if conversation.messages.where(private: false).where.not(id: @message.id).exists?
    return false if SocialSellingCommentEvent.where(inbox_id: inbox.id, igsid: igsid, status: SocialSellingCommentEvent::REPLIED).exists?

    other = inbox.conversations.where(contact_id: contact.id).where.not(id: conversation.id)
    return false if other.where("additional_attributes->'social_lead'->>'status' <> ''").exists?
    return false if Message.where(conversation_id: other.select(:id), private: false, message_type: %i[incoming outgoing]).exists?

    prospect = username.present? && SocialSellingProspect.find_by(inbox_id: inbox.id, username: username)
    !(prospect && (prospect.status == 'ganho' || prospect.approached_at?))
  end
end
