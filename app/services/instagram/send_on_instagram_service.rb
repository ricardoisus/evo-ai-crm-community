class Instagram::SendOnInstagramService < Instagram::BaseSendService
  private

  def channel_class
    Channel::Instagram
  end

  # Deliver a message with the given payload.
  # https://developers.facebook.com/docs/instagram-platform/instagram-api-with-instagram-login/messaging-api
  def send_message(message_content)
    return if Instagram::AmhSafety.blocked_message?(message)

    access_token = channel.access_token
    query = { access_token: access_token }
    instagram_id = channel.instagram_id.presence || 'me'

    options = { body: message_content, query: query }
    if message_content.dig(:message, :quick_replies).present?
      options[:body] = JSON.generate(message_content)
      options[:headers] = { 'Content-Type' => 'application/json' }
    end
    response = HTTParty.post("#{MetaBaseUrl.for(:instagram)}/#{instagram_id}/messages", options)

    process_response(response, message_content)
  end

  def merge_human_agent_tag(params)
    if SocialSelling::Diagnostic.active?(conversation) &&
       (message.sender.is_a?(AgentBot) || message.content_attributes['social_diagnostico_lembrete'])
      return params
    end

    global_config = GlobalConfig.get('ENABLE_INSTAGRAM_CHANNEL_HUMAN_AGENT')

    return params unless global_config['ENABLE_INSTAGRAM_CHANNEL_HUMAN_AGENT']

    params[:messaging_type] = 'MESSAGE_TAG'
    params[:tag] = 'HUMAN_AGENT'
    params
  end
end
