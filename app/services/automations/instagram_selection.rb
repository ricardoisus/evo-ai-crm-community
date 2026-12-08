# frozen_string_literal: true

module Automations
  # Turns an Instagram postback (or quick reply) whose payload is an automation
  # option (aut-<24 hex>-<n>) into an incoming message and hands it to the
  # Gatekeeper. Any other payload (AMH, etc.) is left to the existing flow.
  module InstagramSelection
    module_function

    def payload(messaging)
      value = messaging.dig(:postback, :payload) || messaging.dig(:message, :quick_reply, :payload)
      value if value.is_a?(String) && value.match?(Selection::PATTERN)
    end

    # @return [Boolean] true when the event was an automation selection (handled or swallowed)
    def call(messaging, channel)
      payload = payload(messaging)
      return false if payload.nil?
      return true if messaging.dig(:message, :is_echo).present?

      inbox = ::Inbox.find_by(channel: channel)
      contact_inbox = inbox&.contact_inboxes&.find_by(source_id: messaging.dig(:sender, :id))
      conversation = contact_inbox&.conversations&.order(:created_at)&.last
      return true if conversation.nil?

      mid = messaging.dig(:postback, :mid) || messaging.dig(:message, :mid)
      return true if mid.present? && inbox.messages.exists?(source_id: mid)

      message = conversation.messages.create!(
        inbox: inbox, content: title(messaging, payload), message_type: :incoming, source_id: mid,
        content_attributes: { 'automation_selection' => true }
      )
      Gatekeeper.observe(message, selection: payload)
      true
    rescue StandardError => e
      Rails.logger.warn("[Automations::InstagramSelection] failed (#{e.class})")
      true
    end

    def title(messaging, payload)
      (messaging.dig(:postback, :title) || messaging.dig(:message, :text)).presence || payload
    end
  end
end
