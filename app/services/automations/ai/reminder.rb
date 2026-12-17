# frozen_string_literal: true

module Automations
  module Ai
    # A reminder of the takeover: plain text, with the question still pending and, when the profile name is
    # recognised as a person's, the first name. The last of two or more is the goodbye and is sent only once per session.
    class Reminder < Exchange
      NAME = /\A\p{L}{2,20}\z/

      # claim: { index:, inbound: } taken by the conductor with the session already 'inflight'.
      def deliver(index:, inbound:)
        template = @automation.reminders[index].last
        facts = @session.ai_facts
        question = nil
        if template.include?('{pergunta}') && unread?
          read, closing = read_conversation
          return hand_to_turn(inbound, index, read) if closing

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

      # [facts, whether what was written already asks for an outcome]
      def read_conversation
        reply = read_model(pending_question({}))
        facts = merged_facts(reply)
        closing = %w[wants_human not_interested].include?(reply.intent) ||
                  Qualification.result(facts['situacao'], facts['doenca']).present?
        [facts, closing]
      rescue Unavailable
        [nil, false]
      end

      # Never ask again what was already answered: the turn closes it. Counts as this reminder, and the
      # conversation is not read again.
      def hand_to_turn(inbound, index, facts)
        return unless still_current?(inbound)

        settle(inbound, state: 'pending', reminders_sent: index + 1, last_reminder_at: Time.current,
                        ai_since: @session.ai_since || Time.current, ai_facts: facts.merge('read' => true))
        later
      end

      def personalize(text)
        return text unless text.include?('{nome}')

        name = first_name
        return text.gsub('{nome}') { name.capitalize } if name

        text.gsub(/\{nome\}, |, \{nome\}|\{nome\}/, '').sub(/\A\p{Ll}/, &:upcase)
      end

      # WhatsApp names are often initials, shops or phrases: the model says whether this one is a person's, and
      # only the word already in the profile is ever written. In doubt, or without an answer, no name.
      def first_name
        profile = @conversation.contact.name.to_s.strip
        word = profile.split.first
        return unless word&.match?(NAME)

        word if client.first_name(profile, model: @automation.ai_takeover['model'])&.casecmp?(word)
      rescue Unavailable
        nil
      end
    end
  end
end
