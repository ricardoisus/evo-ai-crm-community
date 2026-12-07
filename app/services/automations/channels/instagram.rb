# frozen_string_literal: true

module Automations
  module Channels
    # Instagram channel adapter. send_text works via the Instagram Graph API;
    # send_choice raises NotImplementedError until Task 8 adds interactive
    # message support (carousel / generic template).
    class Instagram
      def initialize(conversation)
        @conversation = conversation
        @inbox = conversation.inbox
        @channel = @inbox.channel
      end

      # Sends a plain text DM. Returns provider_id or nil.
      def send_text(text)
        message = build_outgoing_message(text)
        service = ::Instagram::SendOnInstagramService.new(message: message)
        service.perform
        message.reload.source_id
      rescue StandardError => e
        Rails.logger.warn("[Automations::Channels::Instagram] send_text failed (#{e.class})")
        nil
      end

      # Interactive choices on Instagram are not yet supported (Task 8).
      def send_choice(_question, _options, _token)
        raise NotImplementedError, 'Instagram interactive choices are not yet supported (Task 8)'
      end

      private

      def build_outgoing_message(text)
        @conversation.messages.create!(
          inbox: @inbox, content: text, message_type: :outgoing,
          content_attributes: { 'automation' => true }
        )
      end
    end
  end
end
