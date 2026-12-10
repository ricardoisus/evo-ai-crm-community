# frozen_string_literal: true

module Automations
  module Channels
    # Sends automation messages via WhatsApp (Evolution provider).
    #
    # Each send returns the provider message id, or nil when the
    # acknowledgement is missing/lost (the caller treats nil as uncertain
    # and must NOT resend).
    #
    # Both send_text and send_choice create the outgoing Message record
    # BEFORE the HTTP call with content_attributes { 'automation' => true,
    # 'whatsapp_observed' => true }. This ensures that:
    #   - The Gatekeeper ignores the echo (automation_message? returns true).
    #   - The attached-inbox echo dedup (source_id match) prevents duplicates.
    #   - On ambiguous delivery (nil provider_id), the message record still
    #     exists with the automation flag, so the echo does not trigger a
    #     human takeover.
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
      #
      # The outgoing Message is created BEFORE the HTTP call (same as send_text)
      # so the echo dedup works even on ambiguous (nil) delivery.
      def send_choice(question, options, _token)
        message = build_outgoing_message(question)
        id = provider.send_choice(@number, question, options)
        finalize_message(message, id)
      rescue StandardError => e
        Rails.logger.warn("[Automations::Channels::Whatsapp] send_choice failed (#{e.class})")
        nil
      end

      IMAGE_MAX_BYTES = 16.megabytes

      # Sends an image from the Typebot (downloaded and stored as the message attachment), with an optional caption.
      # Returns provider_id or nil (uncertain: never resent).
      def send_image(url, caption = nil)
        file = Down.download(url, max_size: IMAGE_MAX_BYTES)
        message = @conversation.messages.new(
          inbox: @inbox, content: caption.to_s, message_type: :outgoing, source: :imported, status: :sent,
          content_attributes: { 'whatsapp_observed' => true, 'automation' => true }
        )
        attachment = message.attachments.new(file_type: :image)
        attachment.file.attach(io: file, filename: file.original_filename.presence || 'imagem.jpg',
                               content_type: file.content_type.presence || 'image/jpeg')
        message.save!
        id = provider.send_message(@number, message)
        finalize_message(message, id)
      rescue StandardError => e
        Rails.logger.warn("[Automations::Channels::Whatsapp] send_image failed (#{e.class})")
        nil
      end

      private

      def provider
        @channel.provider_service
      end

      # Create the outgoing Message before sending so it exists for echo dedup.
      def build_outgoing_message(text)
        @conversation.messages.create!(
          inbox: @inbox, content: text, message_type: :outgoing,
          source: :imported, status: :sent,
          content_attributes: { 'whatsapp_observed' => true, 'automation' => true }
        )
      end

      # Update the message with the provider_id (source_id) on success.
      # On failure (id is false/nil), the message stays without source_id
      # and the adapter returns nil (uncertain delivery). The message record
      # remains with content_attributes['automation'] = true so the echo
      # dedup works: when the Evolution webhook delivers the echo, the
      # attached service's processable_observation? check
      # (inbox.messages.exists?(source_id: raw_message_id)) matches, or
      # the Gatekeeper sees automation_message? = true.
      def finalize_message(message, id)
        return unless id.present? && id.is_a?(String)

        message.update!(source_id: id)
        id
      end
    end
  end
end
