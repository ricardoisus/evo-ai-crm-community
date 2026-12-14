# frozen_string_literal: true

module Automations
  module Ai
    # A reminder of the takeover: plain text, with the question still pending and, when it clearly is one,
    # the first name. The last of two or more is the goodbye and is sent only once per session.
    class Reminder < Exchange
      NAME = /\A\p{L}{2,20}\z/

      # claim: { index:, inbound: } taken by the conductor with the session already 'inflight'.
      def deliver(index:, inbound:)
        template = @automation.reminders[index].last
        facts = @session.ai_facts
        question = nil
        if template.include?('{pergunta}') && unread?
          read = read_facts
          # Without a reading of the taps, the question the buttons were asking is repeated as text.
          read ? facts = read : question = @session.prompt.presence
        end
        text = personalize(template.gsub('{pergunta}') { question || pending_question(facts) })
        return unless still_current?(inbound)

        id = send_text(text)
        return if id.blank?

        facts = facts.merge('farewell_sent' => true) if farewell?(index)
        settle(inbound, state: 'waiting', provider_id: id, ai_facts: facts, reminders_sent: index + 1,
                        last_reminder_at: Time.current, ai_since: @session.ai_since || Time.current)
      end

      private

      def farewell?(index)
        size = @automation.reminders.size
        size > 1 && index == size - 1
      end

      # Taps or messages from before the AI took over were never read: ask the model what is already answered.
      def unread?
        @session.ai_facts.blank? && @conversation.messages.incoming.count > 1
      end

      def read_facts
        merged_facts(read_model(pending_question({})))
      rescue Unavailable
        nil
      end

      def personalize(text)
        name = @conversation.contact.name.to_s.split.first
        return text.gsub('{nome}') { name.capitalize } if name&.match?(NAME)

        text.gsub(/\{nome\}, |, \{nome\}|\{nome\}/, '').sub(/\A\p{Ll}/, &:upcase)
      end
    end
  end
end
