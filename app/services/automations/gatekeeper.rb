# frozen_string_literal: true

module Automations
  # Gatekeeper — runs on every incoming WhatsApp observation.
  #
  # Answers contract (for Task 6 / conductor):
  #   A valid tap appends to session.answers an entry:
  #     { 'answer' => option_title, 'typebot_id' => option_typebot_id, 'sent' => false }
  #   The conductor reads answers.last where sent == false, sends it via Typebot,
  #   then marks sent = true.
  #
  # Does NOT send messages or call Typebot (Task 6).
  class Gatekeeper
    class << self
      def observe(message, selection:)
        conversation = message.conversation
        # Cheap early-out: an existing CRA session is never removed, so a true here
        # is stable. A false could become true by the time we acquire the lock, so
        # we re-check inside the transaction.
        return if CraQualificationSession.exists?(conversation: conversation)

        AutomationSession.transaction(requires_new: true) do
          conversation.lock!
          next if CraQualificationSession.exists?(conversation: conversation)

          session = AutomationSession.open_sessions.find_by(conversation: conversation)
          if session
            advance(session, message, selection)
          elsif message.incoming?
            create_session(conversation, message)
          end
        end
      rescue StandardError => e
        Rails.logger.warn("[Automations::Gatekeeper] observation failed (#{e.class})")
      end

      private

      # --- Advance an existing session ----------------------------------------

      def advance(session, message, selection) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        check_expiry!(session) and return
        check_human!(session, message) and return
        check_conversation_takeover!(session) and return

        if selection && valid_tap?(session, selection)
          apply_tap(session, selection)
        elsif message.incoming? && session.state.in?(%w[waiting inflight]) && session.options.present?
          record_typed(session)
        end
      end

      def check_expiry!(session)
        return false unless session.expires_at <= Time.current

        session.update!(state: 'human')
        true
      end

      def check_human!(session, message)
        return false unless human_takeover?(session, message)

        session.update!(state: 'human')
        true
      end

      def check_conversation_takeover!(session)
        conversation = session.conversation
        return false if conversation.open? && conversation.assignee_id.nil?

        session.update!(state: 'human')
        true
      end

      def human_takeover?(session, message)
        return false unless message.outgoing?
        return false if automation_message?(message)
        return false if greeting_message?(message, session.conversation)

        true
      end

      def automation_message?(message)
        message.content_attributes['automation'] == true ||
          message.content_attributes['cra_qualification'] == true ||
          message.content_attributes['vetorial_agent'] == true ||
          message.sender_type == 'AgentBot'
      end

      def greeting_message?(message, conversation)
        return false if message.content.blank?

        channel = conversation.inbox.channel
        hashes = Array(channel.provider_config['automation_greeting_hashes']).presence ||
                 Array(channel.provider_config['cra_qualification_greeting_hashes'])
        hashes.include?(Digest::SHA256.hexdigest(message.content))
      end

      def valid_tap?(session, selection)
        # Format: aut-<24 hex token>-<index>
        parts = selection.split('-')
        return false unless parts.size == 3

        token_part = parts[1]
        index = parts[2].to_i

        token_part == session.token && index >= 0 && index < session.options.size
      end

      def apply_tap(session, selection)
        index = selection.split('-').last.to_i
        option = session.options[index]
        return unless option

        answer_entry = {
          # The text the Typebot flow expects: the original option, not only the title shown on WhatsApp.
          'answer' => option['content'].presence || option['title'],
          'typebot_id' => option['typebot_id'],
          'sent' => false
        }
        session.update!(
          answers: session.answers + [answer_entry],
          state: 'pending',
          token: SecureRandom.hex(12),
          typed_at: nil
        )
      end

      def record_typed(session)
        return if session.typed_at.present?

        session.update!(typed_at: Time.current)
      end

      # --- Create a new session for an eligible entry -------------------------

      def create_session(conversation, message)
        automation = best_automation(conversation, message)
        return unless automation

        AutomationSession.create!(
          conversation: conversation,
          automation: automation,
          entry_message: message,
          state: 'pending',
          token: SecureRandom.hex(12),
          expires_at: Time.current + automation.expiry_seconds,
          answers: []
        )
      end

      def best_automation(conversation, message)
        inbox = conversation.inbox
        phone = digits(conversation.contact.phone_number.to_s)

        candidates = Automation.where(inbox: inbox).where(status: %w[active test])
        eligible = candidates.select { |a| eligible?(a, conversation, message, phone) }

        # Test-number match wins over active ones regardless of priority
        test_match = eligible.find { |a| a.status == 'test' && test_number?(a, phone) }
        return test_match if test_match

        eligible.select { |a| a.status == 'active' }
                .min_by { |a| [a.priority, a.created_at] }
      end

      def eligible?(automation, conversation, message, phone)
        return false unless reachable?(automation, phone)
        return false unless conversation_eligible?(automation, conversation, message)
        return false unless trigger_matches?(automation, message, phone)

        true
      end

      def reachable?(automation, phone)
        return true if automation.status == 'active'

        # test status: only allowed if phone is in test_numbers
        automation.status == 'test' && test_number?(automation, phone)
      end

      def test_number?(automation, phone)
        Array(automation.test_numbers).any? { |tn| digits(tn) == phone }
      end

      def conversation_eligible?(automation, conversation, message)
        conversation.open? &&
          conversation.assignee_id.nil? &&
          automation.activated_at.present? &&
          conversation.created_at >= automation.activated_at &&
          only_greetings_before?(conversation, message)
      end

      def only_greetings_before?(conversation, message)
        conversation.messages.where.not(id: message.id).all? { |prior| greeting_message?(prior, conversation) }
      end

      def trigger_matches?(automation, message, phone)
        kind = automation.trigger.is_a?(Hash) ? automation.trigger['kind'] : nil
        case kind
        when 'ad'      then ad_trigger?(automation, message, phone)
        when 'first_message' then true
        when 'keyword'       then keyword_trigger?(automation, message)
        end
      end

      def ad_trigger?(automation, message, phone)
        return true if test_number?(automation, phone)
        return false if automation.activated_at.blank?

        # Same rule as the fixed triage; the greeting check follows this inbox's greeting hashes.
        CraQualification::Flow.ad_entry_for?(message, automation.activated_at) do |prior|
          greeting_message?(prior, message.conversation)
        end
      end

      def keyword_trigger?(automation, message)
        keywords = Array(automation.trigger['keywords'])
        normalized_content = normalize(message.content.to_s)
        keywords.any? { |kw| normalized_content.include?(normalize(kw)) }
      end

      def normalize(text)
        # Downcase + remove accents (transliterate)
        I18n.transliterate(text.downcase)
      end

      def digits(phone)
        phone.to_s.gsub(/\D/, '')
      end
    end
  end
end
