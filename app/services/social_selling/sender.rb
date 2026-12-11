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

  # Liga o prospect ao contato/conversa existentes (quem já escreveu à conta). Prefere o contato com contact_inbox
  # (o que o canal criou, com IGSID). Se o prospect estava num contato sem conversa criado pelo Social Selling (card de
  # Perdido), esse contato é fundido no do canal (ContactMergeAction) e o card vai junto.
  def link(prospect)
    channel_contact = self.class.find_contact(@inbox, prospect.username)
    if channel_contact && prospect.contact && prospect.contact.id != channel_contact.id
      merge_into(prospect.contact, channel_contact) if mergeable?(prospect.contact, prospect)
      prospect.contact = channel_contact
    end
    contact = channel_contact || prospect.contact
    return prospect unless contact

    prospect.contact = contact
    prospect.display_name = contact.name if prospect.display_name.blank? && contact.name.present? && contact.name != prospect.username
    conv = Conversation.where(inbox_id: @inbox.id, contact_id: contact.id).order(last_activity_at: :desc).first
    prospect.conversation = conv if conv
    last_in = Message.where(inbox_id: @inbox.id, message_type: :incoming,
                            conversation_id: Conversation.where(inbox_id: @inbox.id, contact_id: contact.id).select(:id))
                     .maximum(:created_at)
    prospect.last_incoming_at = [prospect.last_incoming_at, last_in].compact.max
    ensure_browser_opening(prospect) if conv
    prospect
  end

  # Abertura enviada pelo navegador do homelab e a conversa da Evo: se o eco da Meta (is_echo) trouxe a mensagem,
  # ela já está na conversa; se não, a abertura registrada no prospect é gravada na conversa como mensagem de saída
  # já enviada (source_id preenchido: o canal não reenvia) e entra na sessão do agente (Message#sync_message_event),
  # para ele não responder sem saber o que foi dito.
  def ensure_browser_opening(prospect)
    return if prospect.opening_channel != 'navegador' || prospect.opening_injected_at.present? || prospect.approached_at.blank?
    return if prospect.opening_message.blank? || prospect.conversation.nil?

    conv = prospect.conversation
    echo = opening_echo(prospect, conv)
    if echo
      prospect.add_event('eco', 'A abertura enviada pelo navegador apareceu na conversa (eco da Meta)')
    else
      echo = conv.messages.create!(
        inbox_id: @inbox.id, message_type: :outgoing, content: prospect.opening_message, sender: sender_user,
        source_id: "social_selling_navegador:#{prospect.id}", created_at: prospect.approached_at,
        content_attributes: { 'social_selling_opening' => true, 'sent_via' => 'navegador' }
      )
      prospect.add_event('abertura_registrada', 'Abertura enviada pelo navegador registrada na conversa (sem eco da Meta)')
    end
    prospect.last_message_id ||= echo.id
    prospect.opening_injected_at = Time.current
  rescue StandardError => e
    Rails.logger.error("[SocialSelling] registrar abertura falhou prospect=#{prospect.id.to_s.first(8)} #{e.class.name}")
  end

  # Etiqueta ia-desativada em qualquer conversa do contato nesta caixa: nenhum envio automático.
  def ai_disabled?(prospect)
    return false unless prospect.contact

    Conversation.where(inbox_id: @inbox.id, contact_id: prospect.contact.id).any? { |c| c.label_list.include?(LABEL) }
  end

  ECHO_BEFORE = 10.minutes # approached_at é gravado antes do envio; relógio da Meta pode vir um pouco antes
  ECHO_AFTER = 1.hour      # o envio leva até ~2 min e o webhook pode atrasar

  # O eco (is_echo) da abertura: pelo id quando houver (mensagem já ligada ao prospect ou registrada por nós), senão
  # mensagem de SAÍDA com o mesmo texto da abertura, na janela do envio. Resposta de atendente com outro texto não conta.
  def opening_echo(prospect, conv)
    outgoing = conv.messages.outgoing
    by_id = outgoing.find_by(id: prospect.last_message_id) if prospect.last_message_id.present?
    by_id ||= outgoing.find_by(source_id: "social_selling_navegador:#{prospect.id}")
    return by_id if by_id

    wanted = self.class.comparable(prospect.opening_message)
    outgoing.where(created_at: (prospect.approached_at - ECHO_BEFORE)..(prospect.approached_at + ECHO_AFTER))
            .reorder(:created_at).detect { |m| self.class.comparable(m.content) == wanted }
  end

  def self.comparable(text)
    text.to_s.unicode_normalize(:nfc).gsub(/\r\n?/, "\n").split("\n").map(&:strip).join("\n").strip
  end

  def deliver(prospect, text)
    link(prospect)
    return Result.new(ok: false, code: 'sem_conversa') unless prospect.contact
    return Result.new(ok: false, code: 'sem_janela') unless prospect.window_open?

    conv = open_conversation(prospect)
    return Result.new(ok: false, code: 'ia_desativada') if conv.label_list.include?(LABEL)

    message = conv.messages.create!(inbox_id: @inbox.id, message_type: :outgoing, content: SocialSelling::PlainText.clean(text),
                                    sender: sender_user)
    prospect.conversation = conv
    Result.new(ok: true, code: 'enviado', message: message)
  rescue StandardError => e
    Rails.logger.error("[SocialSelling] envio falhou prospect=#{prospect.id.to_s.first(8)} #{e.class.name}")
    Result.new(ok: false, code: "erro_#{e.class.name.demodulize.underscore}")
  end

  private

  # Só funde contato que o próprio Social Selling criou para o card (sem conversa nem contact_inbox).
  def mergeable?(contact, prospect)
    contact.additional_attributes.to_h['social_selling_prospect_id'].to_s == prospect.id.to_s &&
      !ContactInbox.exists?(contact_id: contact.id)
  end

  def merge_into(old_contact, contact)
    Contact.transaction(requires_new: true) do
      PipelineItem.where(contact_id: old_contact.id).update_all(contact_id: contact.id)
      PipelineItem.where(primary_contact_id: old_contact.id).update_all(primary_contact_id: contact.id)
      DealContact.where(contact_id: old_contact.id).where.not(pipeline_item_id: DealContact.where(contact_id: contact.id).select(:pipeline_item_id))
                 .update_all(contact_id: contact.id)
      DealContact.where(contact_id: old_contact.id).delete_all
      ContactMergeAction.new(base_contact: contact, mergee_contact: old_contact).perform
    end
  rescue StandardError => e
    # ex.: o contato do canal já tem card de contato neste funil (índice único): fica como está, sem fundir
    Rails.logger.warn("[SocialSelling] fusão de contato falhou #{e.class.name}")
  end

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
