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
        if (template.include?('{pergunta}') || @automation.ai_takeover['agent_reminders']) && unread?
          read, closing = read_conversation
          return hand_to_turn(inbound, index, read) if closing

          # Without a reading of the taps, the question the buttons were asking is repeated as text.
          read ? facts = read : question = @session.prompt.presence
        end
        draft = agent_text(index, facts)
        return skip(inbound, index) if draft == :skip

        text = draft || personalize(template.gsub('{pergunta}') { question || pending_question(facts) })
        return unless still_current?(inbound)

        id = send_text(text)
        return if id.blank?

        facts = facts.merge('farewell_sent' => true) if farewell?(index)
        settle(inbound, state: 'waiting', provider_id: id, ai_facts: facts, reminders_sent: index + 1,
                        last_reminder_at: Time.current, ai_since: @session.ai_since || Time.current)
      end

      private

      MAX_TEXT = 500
      FORBIDDEN = Turn::FORBIDDEN

      # The text the agent wrote, :skip when it chose to send nothing, nil when it is off, unavailable or its
      # text is not safe to send: then the configured text goes out.
      def agent_text(index, facts)
        return unless @automation.ai_takeover['agent_reminders']

        system = ReminderPrompt.system(@automation, index: index, size: @automation.reminders.size, facts: facts,
                                                    name: first_name&.capitalize)
        draft = client.reminder(model: @automation.ai_takeover['model'], system: system, history: history)
        return :skip unless draft.deliver

        text = draft.text.gsub(/\s*[—–]\s*/, ', ').strip
        text unless text.blank? || text.length > MAX_TEXT || text.match?(FORBIDDEN)
      rescue Unavailable
        nil
      end

      # Nothing to send in this step: it counts as done, and the last one closes the sequence.
      def skip(inbound, index)
        facts = farewell?(index) ? @session.ai_facts.merge('farewell_sent' => true) : @session.ai_facts
        settle(inbound, state: 'waiting', ai_facts: facts, reminders_sent: index + 1,
                        ai_since: @session.ai_since || Time.current)
      end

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
