# frozen_string_literal: true

module Automations
  module Channels
    # Instagram DM adapter (Instagram Login, graph.instagram.com).
    #
    # Up to 3 options: button template (postback buttons). 4..30 options: generic
    # template carousel without images, 3 buttons per card. No quick replies.
    # Each send returns the provider message id, or nil when the result is
    # failed/uncertain (the caller never resends).
    #
    # The outgoing Message is created BEFORE the HTTP call as `imported` (no
    # SendReplyJob) with content_attributes { 'automation' => true } so the echo
    # webhook cannot be read as a human reply.
    class Instagram
      GRAPH_URL = 'https://graph.instagram.com/v23.0'
      CARD_TITLE_MAX = 80
      QUESTION_MAX = 640
      MORE_OPTIONS = 'Mais opções'

      def initialize(conversation)
        @conversation = conversation
        @inbox = conversation.inbox
        @channel = @inbox.channel
        @recipient_id = conversation.contact_inbox.source_id
      end

      def send_text(text)
        deliver(text, { text: text })
      end

      # The image by its public URL, then the caption as a separate message (Instagram has no captions).
      def send_image(url, caption = nil)
        id = deliver('', { attachment: { type: 'image', payload: { url: url } } })
        return id if id.blank? || caption.blank?

        send_text(caption)
      end

      # options: [{ 'id' => 'aut-<token>-<n>', 'title' => '...' }]
      def send_choice(question, options, _token)
        message = build_payload(question, options)
        deliver(question, message)
      end

      private

      def build_payload(question, options)
        limits = Automations::ChannelLimits.for(@inbox)
        raise Automations::InvalidOptions, 'no options' if options.blank? || options.size > limits[:choice_max]

        if options.size <= limits[:button_max]
          raise Automations::InvalidOptions, 'question too long' if question.to_s.length > QUESTION_MAX

          button_template(question, options)
        else
          raise Automations::InvalidOptions, 'question too long for a card' if question.to_s.length > CARD_TITLE_MAX

          carousel(question, options, limits[:button_max])
        end
      end

      def button_template(question, options)
        { attachment: { type: 'template',
                        payload: { template_type: 'button', text: question, buttons: options.map { postback(_1) } } } }
      end

      def carousel(question, options, per_card)
        elements = options.each_slice(per_card).each_with_index.map do |slice, index|
          { title: index.zero? ? question : MORE_OPTIONS, buttons: slice.map { postback(_1) } }
        end
        { attachment: { type: 'template', payload: { template_type: 'generic', elements: elements } } }
      end

      def postback(option)
        { type: 'postback', title: option['title'], payload: option['id'] }
      end

      def deliver(content, message)
        record = build_outgoing_message(content)
        id = request(message)
        record.update!(source_id: id) if id.present?
        id
      end

      def request(message)
        response = HTTParty.post("#{GRAPH_URL}/#{@channel.instagram_id}/messages",
                                 headers: { 'Authorization' => "Bearer #{@channel.access_token}",
                                            'Content-Type' => 'application/json' },
                                 body: JSON.generate(recipient: { id: @recipient_id }, message: message), timeout: 20)
        body = response.parsed_response
        id = body['message_id'] if body.is_a?(Hash)
        return id if response.success? && id.present?

        Rails.logger.warn("[Automations::Channels::Instagram] send not accepted (http #{response.code})")
        nil
      rescue StandardError => e
        Rails.logger.warn("[Automations::Channels::Instagram] send uncertain (#{e.class})")
        nil
      end

      def build_outgoing_message(text)
        @conversation.messages.create!(
          inbox: @inbox, content: text, message_type: :outgoing, source: :imported, status: :sent,
          content_attributes: { 'automation' => true }
        )
      end
    end
  end
end
