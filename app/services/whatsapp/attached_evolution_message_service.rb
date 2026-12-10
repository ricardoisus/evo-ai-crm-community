# frozen_string_literal: true

# Live observations use the existing inert persistence path. A1 can consume this
# stream explicitly; generic automations/bots/read receipts must not run here.
class Whatsapp::AttachedEvolutionMessageService < Whatsapp::IncomingMessageEvolutionService
  MAX_MEDIA_BYTES = 25.megabytes

  def perform
    return unless params[:instance] == inbox.channel.provider_config['instance_name']

    case params[:event]
    when 'messages.upsert'
      receive_message
    when 'messages.update'
      receive_status
    when 'connection.update'
      state = params.dig(:data, :state)
      inbox.channel.update_provider_connection!({ 'connection' => state }) if %w[open close connecting].include?(state)
    end
  end

  private

  def receive_message
    @raw_message = params[:data]
    @qualification_selection = CraQualification::Interaction.selection(@raw_message) if @raw_message.is_a?(Hash) && CraQualification::Flow.cra?(inbox.channel)
    @automation_selection = Automations::Selection.parse(@raw_message) if @raw_message.is_a?(Hash) && !@qualification_selection
    @intake_content = intake_interactive_text if inbox.channel.provider_config['intake_worker'] == true
    normalize_lid_alternate!
    return observe_reaction if reaction?
    return unless processable_observation?

    @message = @contact = @contact_inbox = nil
    set_individual_contact
    @conversation = @contact_inbox.conversations.order(:created_at).last ||
                    @contact_inbox.conversations.create!(inbox: inbox, contact: @contact, source: :imported, status: :open)
    persist_observation
  end

  def reaction?
    @raw_message.is_a?(Hash) && @raw_message.dig(:message, :reactionMessage).present?
  end

  # A reação só altera uma mensagem já gravada: não precisa de contato nem de telefone.
  def observe_reaction
    return unless %w[user lid].include?(jid_type) && [true, false].include?(@raw_message.dig(:key, :fromMe))

    handle_reaction
  end

  def normalize_lid_alternate!
    return unless @raw_message.is_a?(Hash) && @raw_message.dig(:key, :remoteJid).to_s.end_with?('@lid')

    alternate = @raw_message.dig(:key, :remoteJidAlt).to_s
    @raw_message[:key][:remoteJid] = alternate if alternate.match?(/\A\d{7,15}@s\.whatsapp\.net\z/)
  end

  def processable_observation?
    @raw_message.is_a?(Hash) && raw_message_id.present? && jid_type == 'user' &&
      [true, false].include?(@raw_message.dig(:key, :fromMe)) && !ignore_message? && !historical? &&
      !inbox.messages.exists?(source_id: raw_message_id)
  end

  def persist_observation
    build_message_attributes
    @message.source = :imported
    @message.status = :sent
    @message.content_attributes = @message.content_attributes.merge(
      'whatsapp_observed' => true, 'evolution_attached' => true,
      'evolution_origin' => incoming? ? 'contact' : 'human_device'
    )
    handle_contacts if message_type == 'contacts'
    attach_observed_media if media_attachment?
    LeadAutomations::CaptureEvent.persist_message(@message, raw: @raw_message, inbox: inbox, params: params)
    triage = CraQualification::Flow.observe(@message, selection: @qualification_selection) if CraQualification::Flow.cra?(inbox.channel)
    automation = Automations::Gatekeeper.observe(@message, selection: @automation_selection)
    # The job delivers whichever session this message moved, right after the ingress commits.
    triage.is_a?(CraQualificationSession) ? triage : automation
  end

  def ignore_message?
    return false if @qualification_selection || @automation_selection || @intake_content

    super
  end

  def message_type
    return 'text' if @qualification_selection || @automation_selection || @intake_content

    super
  end

  def message_content
    return CraQualification::Interaction.label(@qualification_selection) if @qualification_selection
    return automation_selection_label if @automation_selection
    return @intake_content if @intake_content

    super
  end

  def intake_interactive_text
    return unless @raw_message.is_a?(Hash)

    msg = @raw_message[:message]
    return unless msg.is_a?(Hash)

    msg.dig(:buttonsResponseMessage, :selectedDisplayText).presence ||
      msg.dig(:templateButtonReplyMessage, :selectedDisplayText).presence ||
      msg.dig(:listResponseMessage, :title).presence ||
      msg.dig(:listMessage, :description).presence || msg.dig(:buttonsMessage, :contentText).presence ||
      msg.dig(:interactiveMessage, :body, :text).presence
  end

  def automation_selection_label
    index = @automation_selection.split('-').last.to_i
    session = AutomationSession.open_sessions.find_by(conversation: @conversation)
    option = session&.options&.dig(index)
    option ? option['title'] : @automation_selection
  end

  def historical?
    start = inbox.channel.provider_config['attachment_started_at'].to_i
    timestamp = @raw_message[:messageTimestamp].to_i
    timestamp /= 1000 if timestamp > 10**12
    timestamp < start
  end

  def set_individual_contact
    phone = Whatsapp::PhoneNumberNormalizer.to_e164("+#{phone_number_from_jid}")
    @contact_inbox = inbox.contact_inboxes.find_by(source_id: phone.delete_prefix('+'))
    @contact = @contact_inbox&.contact || Contact.find_by(phone_number: phone)
    unless @contact
      @contact = Contact.new(name: contact_name.presence || phone, phone_number: phone)
      @contact.passive_observation = true
      @contact.skip_default_pipeline_assignment = true
      @contact.save!
    end
    @contact_inbox ||= ContactInbox.create!(inbox: inbox, contact: @contact, source_id: phone.delete_prefix('+'))
    sync_observed_identity(phone.delete_prefix('+'))
  end

  # Nome real e foto do interlocutor (também na observação passiva): só leitura
  # no WhatsApp (fetchProfilePictureUrl); nada é enviado nem marcado como lido.
  def sync_observed_identity(source_id)
    sync = Whatsapp::ContactIdentitySync.new(@contact)
    sync.sync_name(identity_push_name)
    sync.schedule_avatar(inbox.channel, source_id)
  rescue StandardError => e
    Rails.logger.error "Evolution attached: identity sync failed: #{e.class}"
  end

  def attach_observed_media
    base64 = @raw_message.dig(:message, :base64).to_s.sub(/\Adata:[^;]+;base64,/, '')
    if base64.blank?
      @message.content_attributes['media_unavailable'] = true
      return
    end
    raise ArgumentError, 'Mídia excede o limite' if base64.bytesize > (MAX_MEDIA_BYTES * 4 / 3) + 4

    decoded = Base64.strict_decode64(base64)
    @message.attachments.build(file_type: file_content_type.to_s, file: {
                                 io: StringIO.new(decoded), filename: filename, content_type: message_mimetype || 'application/octet-stream'
                               })
  end

  def receive_status
    updates = params[:data].is_a?(Array) ? params[:data] : [params[:data]]
    updates.each do |update|
      next unless update.is_a?(Hash)

      update_observed_status(update)
    end
  end

  def update_observed_status(update)
    @raw_message = update
    @message = inbox.messages.find_by(source_id: raw_message_id)
    return unless @message && %w[user lid unknown].include?(jid_type)

    status = status_mapper
    Messages::StatusUpdateService.new(@message, status).perform if status.present?
  end
end
