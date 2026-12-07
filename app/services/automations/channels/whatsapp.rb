# frozen_string_literal: true

module Automations
  module Channels
    # Sends automation messages via WhatsApp (Evolution provider).
    #
    # Each send returns the provider message id, or nil when the
    # acknowledgement is missing/lost (the caller treats nil as uncertain
    # and must NOT resend).
    #
    # Outgoing Messages are created with content_attributes
    # { 'automation' => true, 'whatsapp_observed' => true } so the
    # Gatekeeper ignores them and the attached-inbox echo dedup
    # (find_or_create_by source_id) prevents duplicates.
    class Whatsapp
      def initialize(conversation)
        @conversation = conversation
        @inbox = conversation.inbox
        @channel = @inbox.channel
        @number = conversation.contact_inbox.source_id
      end

      # Sends a plain text balloon. Returns provider_id or nil.
      def send_text(text)
        message = build_outgoing_message(text)
        id = provider.send_message(@number, message)
        finalize_message(message, id)
      rescue StandardError => e
        Rails.logger.warn("[Automations::Channels::Whatsapp] send_text failed (#{e.class})")
        nil
      end

      # Sends an interactive choice (buttons or list). Returns provider_id or nil.
      # options: [{ 'id' => 'aut-<token>-<n>', 'title' => '...' }]
      def send_choice(question, options, _token)
        id = provider.send_choice(@number, question, options)
        store_outgoing(id, question) if id.present?
        id.presence
      rescue StandardError => e
        Rails.logger.warn("[Automations::Channels::Whatsapp] send_choice failed (#{e.class})")
        nil
      end

      private

      def provider
        @channel.provider_service
      end

      # Create the outgoing Message before sending so it exists for echo dedup.
      # send_message on the provider returns the provider_id from process_response.
      def build_outgoing_message(text)
        @conversation.messages.create!(
          inbox: @inbox, content: text, message_type: :outgoing,
          source: :imported, status: :sent,
          content_attributes: { 'whatsapp_observed' => true, 'automation' => true }
        )
      end

      # Update the message with the provider_id (source_id) on success.
      # On failure (id is false/nil), the message stays without source_id
      # and the adapter returns nil (uncertain delivery).
      def finalize_message(message, id)
        return unless id.present? && id.is_a?(String)

        message.update!(source_id: id)
        id
      end

      # Echo-dedup pattern copied from CraQualification::Delivery#store_outgoing:
      # find_or_create_by source_id so the attached-inbox observation does not
      # create a duplicate when the same message arrives via the Evolution webhook.
      def store_outgoing(id, content)
        @conversation.messages.find_or_create_by!(source_id: id) do |message|
          message.assign_attributes(
            inbox: @inbox, content: content, message_type: :outgoing,
            source: :imported, status: :sent,
            content_attributes: { 'whatsapp_observed' => true, 'automation' => true }
          )
        end
      end
    end
  end
end
