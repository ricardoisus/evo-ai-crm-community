# Envia uma mensagem do Social Selling pela conversa do Instagram (mesmo caminho de uma mensagem digitada no CRM:
# Message outgoing -> SendReplyJob -> Meta). A mensagem entra na sessão do agente (Message#sync_message_event, PR #79),
# então o agente vê a abertura e os follow-ups quando a pessoa responder.
class SocialSelling::Sender
  Result = Struct.new(:ok, :code, :message, keyword_init: true)
  LABEL = 'ia-desativada'.freeze

  def initialize(setting)
    @setting = setting
    @inbox = setting.inbox
  end

  def self.find_contact(inbox, username)
    Contact.joins(:contact_inboxes).where(contact_inboxes: { inbox_id: inbox.id })
           .where("lower(contacts.additional_attributes->>'social_instagram_user_name') = ?", username.to_s.downcase)
           .order(updated_at: :desc).first
  end

  # Liga o prospect ao contato/conversa existentes (quem já escreveu à conta). Não cria nada.
  def link(prospect)
    contact = prospect.contact || self.class.find_contact(@inbox, prospect.username)
    return prospect unless contact

    prospect.contact = contact
    prospect.display_name = contact.name if prospect.display_name.blank? && contact.name.present?
    conv = Conversation.where(inbox_id: @inbox.id, contact_id: contact.id).order(last_activity_at: :desc).first
    prospect.conversation = conv if conv
    last_in = Message.where(inbox_id: @inbox.id, message_type: :incoming,
                            conversation_id: Conversation.where(inbox_id: @inbox.id, contact_id: contact.id).select(:id))
                     .maximum(:created_at)
    prospect.last_incoming_at = [prospect.last_incoming_at, last_in].compact.max
    prospect
  end

  def deliver(prospect, text)
    link(prospect)
    return Result.new(ok: false, code: 'sem_conversa') unless prospect.contact
    return Result.new(ok: false, code: 'sem_janela') unless prospect.window_open?

    conv = open_conversation(prospect)
    return Result.new(ok: false, code: 'ia_desativada') if conv.label_list.include?(LABEL)

    message = conv.messages.create!(inbox_id: @inbox.id, message_type: :outgoing, content: text, sender: sender_user)
    prospect.conversation = conv
    Result.new(ok: true, code: 'enviado', message: message)
  rescue StandardError => e
    Rails.logger.error("[SocialSelling] envio falhou prospect=#{prospect.id.to_s.first(8)} #{e.class.name}")
    Result.new(ok: false, code: "erro_#{e.class.name.demodulize.underscore}")
  end

  private

  # Conversa aberta/pendente mais recente; se só houver resolvida (ou nenhuma), abre uma nova para o mesmo contato.
  def open_conversation(prospect)
    scope = Conversation.where(inbox_id: @inbox.id, contact_id: prospect.contact.id)
    scope.where(status: %i[open pending]).order(last_activity_at: :desc).first ||
      Conversation.create!(inbox_id: @inbox.id, contact_id: prospect.contact.id, status: :open,
                           contact_inbox: ContactInbox.find_by(inbox_id: @inbox.id, contact_id: prospect.contact.id))
  end

  def sender_user
    User.find_by(id: @setting[:sender_user_id])
  end
end
