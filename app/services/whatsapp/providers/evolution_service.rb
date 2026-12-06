require 'base64'

class Whatsapp::Providers::EvolutionService < Whatsapp::Providers::BaseService
  def send_message(phone_number, message)
    @message = message
    @phone_number = phone_number

    if message.content_attributes.to_h['shared_contacts'].present?
      send_contact_message(phone_number, message)
    elsif message.attachments.present?
      send_attachment_message(phone_number, message)
    elsif message.content_type == 'input_select'
      send_interactive_message(phone_number, message)
    elsif message.content.present?
      send_text_message(phone_number, message)
    else
      @message.update!(is_unsupported: true)
      return
    end
  end

  # Unlike the generic interactive sender, a lost acknowledgement must not
  # trigger a text fallback or a second send.
  def send_cra_qualification(number, step, token)
    endpoint, payload = CraQualification::Interaction.request(step, token, whatsapp_channel)
    post_choice(number, endpoint, payload, log_tag: 'CRA_QUALIFICATION')
  rescue StandardError => e
    Rails.logger.warn("[CRA_QUALIFICATION] send acknowledgement unavailable (#{e.class})")
    nil
  end

  # Generic interactive choice (up to 3 options as buttons, 4..10 as a list). Returns the provider
  # message id, or nil when the acknowledgement is missing/lost (the caller treats that as uncertain).
  # Invalid option counts raise before any request is made.
  def send_choice(number, question, options)
    endpoint, payload = CraQualification::Interaction.choice_request(question, options)
    post_choice(number, endpoint, payload)
  end

  # Propagates an agent's message deletion to WhatsApp (delete-for-everyone).
  # Returns true when the provider acknowledged the revoke.
  def delete_message(message)
    return false if api_base_path.blank? || instance_name.blank?
    return false if message.source_id.blank?

    remote_jid = remote_jid_for(message)
    return false if remote_jid.blank?

    response = HTTParty.delete(
      "#{api_base_path}/chat/deleteMessageForEveryone/#{instance_path}",
      headers: api_headers,
      body: { id: message.source_id, remoteJid: remote_jid, fromMe: message.outgoing? }.to_json,
      timeout: 10
    )
    return true if response.success?

    Rails.logger.warn("Evolution API: deleteMessageForEveryone failed (#{response.code}) for source_id=#{message.source_id}")
    false
  end

  # Reage (ou remove, com emoji vazio) a uma mensagem já existente no WhatsApp.
  def send_reaction(message, emoji)
    key = reaction_key(message)
    return false unless key

    response = HTTParty.post(
      "#{api_base_path}/message/sendReaction/#{instance_path}",
      headers: api_headers,
      body: { key: key, reaction: emoji }.to_json,
      timeout: 10
    )
    return true if response.success?

    Rails.logger.warn("Evolution API: sendReaction failed (#{response.code}) for source_id=#{message.source_id}")
    false
  rescue StandardError => e
    Rails.logger.warn("Evolution API: sendReaction error #{e.class} for source_id=#{message.source_id}")
    false
  end

  def send_template(phone_number, template_info)
    # Evolution API doesn't support template messages in the same way
    # For now, we'll send a regular text message
    Rails.logger.warn "Evolution API doesn't support template messages, sending as text"
    send_text_message(phone_number, build_template_text(template_info))
  end

  def sync_templates
    # Evolution API doesn't have template syncing like WhatsApp Cloud
    # Templates are managed internally via create_template
    Rails.logger.debug "Evolution: Templates are managed internally, no external sync needed"
  end

  def create_template(template_data)
    # Evolution doesn't have external template API
    # Store template internally in message_templates JSONB field
    Rails.logger.info "Evolution: Creating template internally - #{template_data['name']}"
    
    current_templates = whatsapp_channel.message_templates || []
    # Ensure current_templates is always an array (fix for existing data)
    current_templates = [] unless current_templates.is_a?(Array)
    
    # Create internal template structure
    internal_template = {
      'id' => SecureRandom.uuid,
      'name' => template_data['name'],
      'category' => template_data['category'],
      'language' => template_data['language'],
      'status' => 'APPROVED', # Evolution templates are always approved
      'components' => template_data['components'],
      'created_at' => Time.current.iso8601,
      'updated_at' => Time.current.iso8601
    }
    
    # Add to existing templates
    current_templates << internal_template
    
    # Templates are now stored in message_templates table, not in JSONB column
    # No need to update channel columns
    
    Rails.logger.info "Evolution: Template created internally with ID #{internal_template['id']}"
    internal_template
  end

  def update_template(template_id, template_data)
    Rails.logger.info "Evolution: Updating template internally - #{template_id}"
    
    current_templates = whatsapp_channel.message_templates || []
    # Ensure current_templates is always an array
    current_templates = [] unless current_templates.is_a?(Array)
    template_index = current_templates.find_index { |t| t['id'] == template_id }
    
    return nil unless template_index
    
    # Update existing template
    current_templates[template_index].merge!(
      'name' => template_data['name'],
      'category' => template_data['category'],
      'language' => template_data['language'],
      'components' => template_data['components'],
      'updated_at' => Time.current.iso8601
    )
    
    # Templates are now stored in message_templates table, not in JSONB column
    # No need to update channel columns
    
    Rails.logger.info "Evolution: Template updated internally"
    current_templates[template_index]
  end

  def delete_template(template_name)
    Rails.logger.info "Evolution: Deleting template internally - #{template_name}"
    
    current_templates = whatsapp_channel.message_templates || []
    # Ensure current_templates is always an array
    current_templates = [] unless current_templates.is_a?(Array)
    template_index = current_templates.find_index { |t| t['name'] == template_name }
    
    return false unless template_index
    
    # Remove template from array
    deleted_template = current_templates.delete_at(template_index)
    
    # Templates are now stored in message_templates table, not in JSONB column
    # No need to update channel columns
    
    Rails.logger.info "Evolution: Template deleted internally"
    true
  end

  def validate_provider_config?
    api_url = whatsapp_channel.provider_config['api_url'].presence || GlobalConfigService.load('EVOLUTION_API_URL', '').to_s.strip
    admin_token = whatsapp_channel.provider_config['admin_token'].presence || GlobalConfigService.load('EVOLUTION_ADMIN_SECRET', '').to_s.strip
    
    # Try multiple keys for instance name
    instance_name = whatsapp_channel.provider_config['instance_name'].presence || 
                    whatsapp_channel.provider_config['instanceName'].presence ||
                    whatsapp_channel.provider_config['name'].presence

    return false if api_url.blank? || admin_token.blank? || instance_name.blank?

    # Test connection to Evolution API root endpoint
    response = HTTParty.get(
      api_url.chomp('/') + '/',
      headers: {
        'apikey' => admin_token,
        'Content-Type' => 'application/json'
      },
      timeout: 10
    )

    response.success? && (response.parsed_response['status'] == 200 || response.code == 200)
  rescue StandardError => e
    Rails.logger.error "Evolution API validation error: #{e.message}"
    false
  end

  def api_headers
    admin_token = whatsapp_channel.provider_config['admin_token'].presence || GlobalConfigService.load('EVOLUTION_ADMIN_SECRET', '').to_s.strip
    {
      'apikey' => admin_token,
      'Content-Type' => 'application/json'
    }
  end

  def media_url(media_id)
    # Evolution API media endpoint
    "#{api_base_path}/media/#{media_id}"
  end

  # Fetches the group subject (real name) for a group JID via Evolution API REST.
  # Cached in Redis for 1h per (channel, group_jid) so we don't hammer the API on
  # every webhook. Returns nil on any failure — caller handles the fallback.
  def fetch_group_subject(group_jid)
    return nil if group_jid.blank?
    return nil if api_base_path.blank? || instance_name.blank?

    cache_key = "evolution:group_subject:#{whatsapp_channel.id}:#{group_jid}"
    cached = Redis::Alfred.get(cache_key)
    return cached if cached.present?

    url = "#{api_base_path}/group/findGroupInfos/#{instance_path}?groupJid=#{URI.encode_www_form_component(group_jid)}"
    response = HTTParty.get(url, headers: api_headers, timeout: 5)
    return nil unless response.success?

    parsed = response.parsed_response
    subject = parsed.is_a?(Hash) ? (parsed['subject'].presence || parsed.dig('groupMetadata', 'subject').presence) : nil
    Redis::Alfred.setex(cache_key, subject, 1.hour) if subject.present?
    subject
  rescue StandardError => e
    Rails.logger.warn "Evolution API: fetch_group_subject failed for #{group_jid}: #{e.message}"
    nil
  end

  def subscribe_to_webhooks
    # Evolution API webhook subscription if needed
    Rails.logger.info 'Evolution API webhook subscription not implemented'
  end

  def unsubscribe_from_webhooks
    # Evolution API webhook unsubscription if needed
    Rails.logger.info 'Evolution API webhook unsubscription not implemented'
  end

  def disconnect_channel_provider
    return if whatsapp_channel.provider_config['instance_name'].blank?

    instance_name = whatsapp_channel.provider_config['instance_name']

    # First try logout
    logout_success = try_logout_instance(instance_name)

    # If logout fails, try to delete the instance
    return if logout_success

    Rails.logger.info "Evolution API: Logout failed, attempting to delete instance #{instance_name}"
    try_delete_instance(instance_name)
  end

  # Fetch a contact's WhatsApp profile picture URL via Evolution API.
  # Returns the URL string when present, or nil on any failure / missing picture.
  # The endpoint is best-effort — Evolution responses vary across versions, so we
  # accept several common shapes for the picture URL field.
  def fetch_profile_picture_url(phone_number)
    number = phone_number.to_s.delete('+')
    return nil if number.blank? || api_base_path.blank? || instance_name.blank?

    response = HTTParty.post(
      "#{api_base_path}/chat/fetchProfilePictureUrl/#{instance_path}",
      headers: api_headers,
      body: { number: number }.to_json,
      open_timeout: 5,
      read_timeout: 10
    )

    unless response.success?
      Rails.logger.warn "Evolution API: fetchProfilePictureUrl HTTP #{response.code}"
      return nil
    end

    parsed = response.parsed_response
    unless parsed.is_a?(Hash)
      Rails.logger.warn "Evolution API: fetchProfilePictureUrl returned non-Hash body (#{parsed.class})"
      return nil
    end

    if parsed['error'].present? || parsed['status'].to_s == 'error'
      Rails.logger.warn "Evolution API: fetchProfilePictureUrl 200 OK with error body: #{parsed['error'] || parsed['message']}"
      return nil
    end

    url = parsed['profilePictureUrl'].presence ||
          parsed.dig('data', 'profilePictureUrl').presence ||
          parsed['profilePicUrl'].presence
    url.presence
  rescue StandardError => e
    Rails.logger.error "Evolution API: fetchProfilePictureUrl error: #{e.class} - #{e.message}"
    nil
  end

  # Perfil conhecido pela Evolution para um número: { push_name:, profile_picture_url: }.
  # Só leitura (POST /chat/findContacts); usado pela tarefa de backfill de nome/foto.
  def fetch_contact_profile(phone_number)
    number = phone_number.to_s.delete('+')
    return nil if number.blank? || api_base_path.blank? || instance_name.blank?

    response = HTTParty.post(
      "#{api_base_path}/chat/findContacts/#{instance_path}",
      headers: api_headers,
      body: { where: { remoteJid: "#{number}@s.whatsapp.net" } }.to_json,
      open_timeout: 5,
      read_timeout: 15
    )
    return nil unless response.success?

    entry = response.parsed_response
    entry = entry.first if entry.is_a?(Array)
    return nil unless entry.is_a?(Hash)

    { push_name: entry['pushName'].presence, profile_picture_url: entry['profilePicUrl'].presence }
  rescue StandardError => e
    Rails.logger.error "Evolution API: findContacts error: #{e.class}"
    nil
  end

  private

  def try_logout_instance(instance_name)
    logout_url = "#{api_base_path}/instance/logout/#{instance_path}"
    Rails.logger.info "Evolution API: Attempting logout for instance #{instance_name} at #{logout_url}"

    response = HTTParty.delete(
      logout_url,
      headers: api_headers,
      timeout: 30
    )

    Rails.logger.info "Evolution API logout response: #{response.code} - #{response.body}"

    if response.success?
      Rails.logger.info "Evolution API: Successfully logged out instance #{instance_name}"
      true
    else
      Rails.logger.warn "Evolution API: Logout failed for instance #{instance_name} - #{response.code}: #{response.body}"
      false
    end
  rescue StandardError => e
    Rails.logger.error "Evolution API: Logout error for instance #{instance_name} - #{e.message}"
    false
  end

  def try_delete_instance(instance_name)
    delete_url = "#{api_base_path}/instance/delete/#{instance_path}"
    Rails.logger.info "Evolution API: Attempting delete for instance #{instance_name} at #{delete_url}"

    response = HTTParty.delete(
      delete_url,
      headers: api_headers,
      timeout: 30
    )

    Rails.logger.info "Evolution API delete response: #{response.code} - #{response.body}"

    if response.success?
      Rails.logger.info "Evolution API: Successfully deleted instance #{instance_name}"
      true
    else
      Rails.logger.warn "Evolution API: Delete failed for instance #{instance_name} - #{response.code}: #{response.body}"
      false
    end
  rescue StandardError => e
    Rails.logger.error "Evolution API: Delete error for instance #{instance_name} - #{e.message}"
    Rails.logger.error e.backtrace.join("\n")
    false
  end

  def api_base_path
    api_url = whatsapp_channel.provider_config['api_url'].presence || GlobalConfigService.load('EVOLUTION_API_URL', '').to_s.strip
    api_url&.chomp('/')
  end

  def instance_name
    whatsapp_channel.provider_config['instance_name']
  end

  # Instance names may contain spaces ("CR Advogados"); raw they make an invalid URI.
  def instance_path
    ERB::Util.url_encode(instance_name.to_s)
  end

  def reaction_key(message)
    return if api_base_path.blank? || instance_name.blank? || message.source_id.blank?

    remote_jid = remote_jid_for(message)
    return if remote_jid.blank?

    { remoteJid: remote_jid, fromMe: message.outgoing? || message.template?, id: message.source_id }
  end

  def remote_jid_for(message)
    source_id = message.conversation&.contact_inbox&.source_id.to_s
    return nil if source_id.blank?
    return source_id if source_id.include?('@')

    "#{source_id.delete('+')}@s.whatsapp.net"
  end

  def post_choice(number, endpoint, payload, log_tag: 'EVOLUTION_CHOICE')
    response = HTTParty.post(
      "#{api_base_path}/message/#{endpoint}/#{instance_path}",
      headers: api_headers, body: payload.merge(number: number).to_json, timeout: 8
    )
    response.parsed_response.dig('key', 'id').presence if response.success? && response.parsed_response.is_a?(Hash)
  rescue StandardError => e
    Rails.logger.warn("[#{log_tag}] send acknowledgement unavailable (#{e.class})")
    nil
  end

  def send_interactive_message(phone_number, message)
    clean_number = phone_number.delete('+')
    items = filter_valid_items(message.content_attributes&.dig('items') || [])

    if items.empty?
      Rails.logger.warn "[Evolution] Interactive message has no valid items, falling back to text"
      return send_text_message(phone_number, message)
    end

    if items.length <= 3
      send_button_message(clean_number, message, items)
    else
      send_list_message(clean_number, message, items)
    end
  rescue StandardError => e
    Rails.logger.error "[Evolution] Interactive message failed (#{e.message}), falling back to text"
    send_text_message(phone_number, message)
  end

  def send_button_message(clean_number, message, items)
    buttons = items.map do |item|
      { type: 'reply', displayText: item['title'].to_s.truncate(20), id: item['value'].to_s }
    end

    content = interactive_body_text(message)

    body = {
      number: clean_number,
      title: content.truncate(60),
      description: content,
      footer: 'Evo CRM',
      buttons: buttons
    }

    Rails.logger.info "[Evolution] Sending button message to #{clean_number} with #{buttons.length} buttons"

    response = HTTParty.post(
      "#{api_base_path}/message/sendButtons/#{instance_path}",
      headers: api_headers,
      body: body.to_json
    )

    process_response(response)
  end

  def send_list_message(clean_number, message, items)
    rows = items.first(10).map do |item|
      { rowId: item['value'].to_s, title: item['title'].to_s.truncate(24), description: '' }
    end

    if items.length > 10
      Rails.logger.warn "[Evolution] List truncated from #{items.length} to 10 rows (WhatsApp limit)"
    end

    content = interactive_body_text(message)

    body = {
      number: clean_number,
      title: content.truncate(60),
      description: content,
      buttonText: I18n.t('whatsapp.interactive.list_button', default: 'Menu'),
      footerText: 'Evo CRM',
      sections: [{ title: I18n.t('whatsapp.interactive.list_section', default: 'Options'), rows: rows }]
    }

    Rails.logger.info "[Evolution] Sending list message to #{clean_number} with #{rows.length} rows"

    response = HTTParty.post(
      "#{api_base_path}/message/sendList/#{instance_path}",
      headers: api_headers,
      body: body.to_json
    )

    process_response(response)
  end

  def filter_valid_items(items)
    return [] unless items.is_a?(Array)

    valid, rejected = items.partition { |item| item['title'].present? && item['value'].present? }
    if rejected.any?
      Rails.logger.warn "[Evolution] Filtered #{rejected.length} items missing title or value"
    end
    valid
  end

  def send_text_message(phone_number, message)
    raw_content = message.respond_to?(:content) ? message.content : message.to_s

    response = HTTParty.post(
      "#{api_base_path}/message/sendText/#{instance_path}",
      headers: api_headers,
      body: {
        number: phone_number.delete('+'),
        text: outbound_text(message, raw_content)
      }.merge(quoted_params(message)).to_json
    )

    process_response(response)
  end

  # Texto encaminhado de terceiros chega byte a byte (links com &, sinais < >). O escrito no CRM
  # mantém a formatação convertida, sem as entidades HTML que a conversão introduz.
  def outbound_text(message, content)
    attributes = message.respond_to?(:content_attributes) ? message.content_attributes.to_h.with_indifferent_access : {}
    return html_to_whatsapp(content) unless attributes[:forwarded]
    return CGI.unescapeHTML(html_to_whatsapp(content)) if attributes[:forwarded_markup]

    content.to_s
  end

  # Citação de resposta: a Evolution localiza a original pelo id do WhatsApp.
  # Sem pai nesta conversa ou sem source_id, a mensagem segue sem citação.
  def quoted_params(message)
    return {} unless message.respond_to?(:content_attributes)

    parent_id = message.content_attributes.to_h.with_indifferent_access[:in_reply_to]
    return {} if parent_id.blank?

    source_id = message.conversation.messages.find_by(id: parent_id)&.source_id
    source_id.present? ? { quoted: { key: { id: source_id } } } : {}
  end

  def send_contact_message(phone_number, message)
    contacts = message.content_attributes['shared_contacts'].map { |contact| contact_card(contact.to_h.stringify_keys) }

    response = HTTParty.post(
      "#{api_base_path}/message/sendContact/#{instance_path}",
      headers: api_headers,
      body: { number: phone_number.delete('+'), contact: contacts.uniq }.to_json
    )

    process_response(response)
  end

  # wuid é o número no WhatsApp: o waid do vCard, que pode diferir do telefone escrito.
  def contact_card(contact)
    phone = Array(contact['phones']).first.to_s
    wuid = Array(contact['waids']).first.presence || phone.delete('^0-9')
    { fullName: contact['name'], phoneNumber: phone, wuid: wuid, organization: contact['organization'].presence }.compact
  end

  def send_attachment_message(phone_number, message)
    attachment = message.attachments.first

    unless attachment
      Rails.logger.error "[Evolution] No attachment found for message #{message.id}"
      return false
    end

    case attachment.file_type
    when 'image'
      send_media_message(phone_number, message, 'sendMedia')
    when 'audio'
      send_audio_message(phone_number, message)
    when 'video'
      send_media_message(phone_number, message, 'sendMedia')
    when 'file'
      send_media_message(phone_number, message, 'sendMedia')
    else
      # Fallback to text message
      send_text_message(phone_number, message)
    end
  end

  def send_media_message(phone_number, message, endpoint)
    attachment = message.attachments.first

    media_url = generate_media_url(attachment)

    Rails.logger.info "[Evolution Media] Sending #{attachment.file_type} with URL: #{media_url}"

    response = HTTParty.post(
      "#{api_base_path}/message/#{endpoint}/#{instance_path}",
      headers: api_headers,
      body: {
        number: phone_number.delete('+'),
        mediatype: map_file_type_to_evolution_media_type(attachment.file_type),
        media: media_url,
        caption: outbound_text(message, message.content.to_s),
        fileName: attachment.file.filename.to_s
      }.merge(quoted_params(message)).to_json
    )

    process_response(response)
  end

  # Evolution API/Baileys only accepts document/image/video/audio as mediatype.
  # The 'file' enum value (PDF/Word/etc.) must be sent as 'document', mirroring
  # EvolutionGoService#map_file_type_to_evolution_go and NotificameService.
  def map_file_type_to_evolution_media_type(file_type)
    case file_type
    when 'image' then 'image'
    when 'audio' then 'audio'
    when 'video' then 'video'
    when 'file' then 'document'
    else 'document'
    end
  end

  def send_audio_message(phone_number, message)
    attachment = message.attachments.first

    # Try direct public URL first (for public S3 buckets)
    quoted = quoted_params(message)
    result = send_audio_with_direct_url(phone_number, attachment, quoted)

    # If direct URL fails, try base64
    if !result && attachment.file.attached?
      Rails.logger.info '[Evolution Audio] Direct URL failed, trying base64'
      result = send_audio_with_base64(phone_number, attachment, quoted)
    end

    result
  end

  def send_audio_with_direct_url(phone_number, attachment, quoted)
    audio_url = generate_media_url(attachment)

    Rails.logger.info "[Evolution Audio] Trying URL: #{audio_url}"

    body_data = {
      number: phone_number.delete('+'),
      audio: audio_url
    }.merge(quoted)

    Rails.logger.info "[Evolution Audio] Request body: #{body_data.to_json}"

    response = HTTParty.post(
      "#{api_base_path}/message/sendWhatsAppAudio/#{instance_path}",
      headers: api_headers,
      body: body_data.to_json,
      timeout: 60
    )

    Rails.logger.info "[Evolution Audio] Response status: #{response.code}"
    Rails.logger.info "[Evolution Audio] Response body: #{response.body}"

    process_response(response)
  end

  def generate_media_url(attachment)
    return attachment.file_url unless attachment.file.attached?

    # App-proxied by default (EVO-2006): a presigned S3/MinIO URL carries the
    # STORAGE_ENDPOINT host inside the SigV4 signature, so an internal endpoint
    # is unreachable by the Evolution API container and cannot be rewritten.
    # See BlobUrlOptions.outbound_media_url for the delivery-mode/TTL rules.
    media_url = BlobUrlOptions.outbound_media_url(attachment.file.blob)

    Rails.logger.info "[Evolution Media] Outbound media URL with 15-minute TTL (host: #{BlobUrlOptions.effective_url_options[:host]})"
    media_url
  end

  def send_audio_with_base64(phone_number, attachment, quoted)
    # Convert to base64 - Evolution API expects just the base64 string
    buffer = Base64.strict_encode64(attachment.file.download)

    Rails.logger.info "[Evolution Audio] Trying base64 (size: #{buffer.length})"

    body_data = {
      number: phone_number.delete('+'),
      audio: buffer  # Just the base64 string, no data URI prefix
    }.merge(quoted)

    response = HTTParty.post(
      "#{api_base_path}/message/sendWhatsAppAudio/#{instance_path}",
      headers: api_headers,
      body: body_data.to_json,
      timeout: 60
    )

    Rails.logger.info "[Evolution Audio] Base64 Response status: #{response.code}"
    Rails.logger.info "[Evolution Audio] Base64 Response body: #{response.body}"

    process_response(response)
  end

  def build_template_text(template_info)
    # Convert template info to plain text for Evolution API
    text = template_info[:name] || 'Template Message'
    if template_info[:parameters].present?
      template_info[:parameters].each_with_index do |param, index|
        text = text.gsub("{{#{index + 1}}}", param)
      end
    end
    text
  end

  def process_response(response)
    if response.success?
      parsed_response = response.parsed_response
      return parsed_response.dig('key', 'id') || parsed_response['messageId'] || true
    end

    Rails.logger.error "Evolution API error: #{response.code} - #{response.body}"
    false
  end
end
