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
          session = replace_on_new_click(session, message) if session
          if session
            advance(session, message, selection)
            session
          elsif message.incoming?
            create_session(conversation, message)
          end
        end
      rescue StandardError => e
        Rails.logger.warn("[Automations::Gatekeeper] observation failed (#{e.class})")
        nil
      end

      private

      # --- Advance an existing session ----------------------------------------

      def advance(session, message, selection) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        check_expiry!(session) and return
        check_human!(session, message) and return
        check_conversation_takeover!(session) and return

        note_inbound(session) if message.incoming?
        LeadSignals.record(session, message) if message.incoming? && selection.blank?

        if session.automation.ai_session?(session)
          return hand_to_ai(session) if message.incoming? && ai_takes?(session, selection)
          # A repeated or old tap before the AI: the reminders take care of it.
          return if selection && !valid_tap?(session, selection)
        end

        if selection && valid_tap?(session, selection)
          apply_tap(session, selection)
        elsif message.incoming? && human_request?(session, message)
          notify(session, 'human_request')
        elsif message.incoming? && session.state == 'waiting' && session.input_kind == 'text'
          typed_text(message).present? && selection.blank? ? apply_text(session, message) : invalid_reply(session)
        elsif message.incoming? && session.state.in?(%w[waiting inflight]) && session.options.present?
          session.automation.invalid_reply_text && session.state == 'waiting' ? invalid_reply(session) : record_typed(session)
        end
      end

      # --- Flow settings (Automation#settings; inert when empty) ---------------

      # Activity from the lead: base of the reminders and, with idle_expiry, of the session expiry.
      def note_inbound(session)
        attrs = { last_inbound_at: Time.current }
        if session.automation.ai_session?(session)
          attrs[:expires_at] = Time.current + Automation::AI_EXPIRY
          attrs[:reminders_sent] = 0
        elsif session.automation.idle_expiry?
          attrs[:expires_at] = Time.current + session.automation.expiry_seconds
        end
        session.update!(attrs)
      end

      # --- AI takeover ----------------------------------------------------------

      # Once the AI took over, everything the person sends is for it. Before that, a tap stays on the
      # Typebot path and anything else hands over, as long as the buttons already went out.
      def ai_takes?(session, selection)
        return true if session.ai_since

        selection.blank? && session.typebot_session_id.present?
      end

      # An 'inflight' session is left as is: whoever is sending notices the new message and schedules the turn.
      def hand_to_ai(session)
        attrs = { ai_since: session.ai_since || Time.current, typed_at: nil, notice: nil }
        attrs[:state] = 'pending' if session.state.in?(%w[waiting pending])
        session.update!(attrs)
      end

      def human_request?(session, message)
        keywords = session.automation.human_keywords
        return false if keywords.empty? || session.state != 'waiting'

        text = normalize(typed_text(message)).squish
        keywords.any? { |kw| text.include?(kw) }
      end

      def typed_text(message)
        message.content.to_s.strip
      end

      # A notice is sent by the conductor (it may call the channel); the gatekeeper only records it.
      def notify(session, notice)
        session.update!(notice: notice, state: 'pending')
      end

      def invalid_reply(session)
        return record_typed(session) unless session.automation.invalid_reply_text

        count = session.invalid_count + 1
        session.update!(invalid_count: count)
        notify(session, count >= session.automation.invalid_max ? 'give_up' : 'invalid')
      end

      def apply_text(session, message)
        session.update!(
          answers: session.answers + [{ 'answer' => typed_text(message)[0, 2000], 'sent' => false }],
          state: 'pending', token: SecureRandom.hex(12), typed_at: nil, invalid_count: 0, reminders_sent: 0
        )
      end

      # --- New ad click while a session is open --------------------------------

      def replace_on_new_click(session, message)
        automation = session.automation
        return session unless message.incoming? && automation.new_click_restarts? && generic_ad_entry?(automation, message)
        return session if same_click?(session, message)

        session.update!(state: 'human', result: 'replaced:new_click')
        nil
      end

      def same_click?(session, message)
        previous = click_of(session.entry_message)
        previous.present? && previous == click_of(message)
      end

      def click_of(message)
        message&.content_attributes&.dig('lead_acquisition', 'ctwa_clid')
      end

      def check_expiry!(session)
        return false unless session.expires_at <= Time.current

        session.update!(state: 'human', result: 'handoff:expired')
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
        Authorship.team?(message, session.conversation)
      end

      def automation_message?(message)
        Authorship.automation?(message)
      end

      def greeting_message?(message, conversation)
        Authorship.greeting?(message, conversation)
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
          typed_at: nil,
          invalid_count: 0,
          reminders_sent: 0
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

        lifetime = automation.ai_takeover ? Automation::AI_EXPIRY : automation.expiry_seconds
        AutomationSession.create!(
          conversation: conversation,
          automation: automation,
          entry_message: message,
          state: 'pending',
          token: SecureRandom.hex(12),
          expires_at: Time.current + lifetime,
          last_inbound_at: Time.current,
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
        return reentry_eligible?(automation, conversation) if automation.new_click_restarts?

        conversation.open? &&
          conversation.assignee_id.nil? &&
          automation.activated_at.present? &&
          conversation.created_at >= automation.activated_at &&
          only_greetings_before?(conversation, message)
      end

      # "New click restarts": an old conversation qualifies again on a new ad click, unless a person
      # took it over (the last session ended with someone from the team, not by expiry or a newer click).
      def reentry_eligible?(automation, conversation)
        return false unless conversation.assignee_id.nil? && automation.activated_at.present?

        last = AutomationSession.where(conversation: conversation).order(:created_at).last
        last.nil? || last.state == 'done' || last.result.in?(%w[handoff:expired replaced:new_click])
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

        return generic_ad_entry?(automation, message) unless CraQualification::Flow.cra?(message.conversation.inbox.channel)

        # Same rule as the fixed triage; the greeting check follows this inbox's greeting hashes.
        CraQualification::Flow.ad_entry_for?(message, automation.activated_at) do |prior|
          greeting_message?(prior, message.conversation)
        end
      end

      # Any other inbox: the ad signal (click ID or ad reply) must belong to this very message and be newer
      # than the activation.
      def generic_ad_entry?(automation, message)
        signal = message.content_attributes['lead_acquisition'] || {}
        return false unless message.incoming? && automation.activated_at.present?
        return false unless signal['ctwa_clid'].present? || signal['tracking_ad_referral'] == true
        return false if signal['provider_message_id'].present? && signal['provider_message_id'] != message.source_id

        Time.iso8601(signal.fetch('occurred_at')) >= automation.activated_at
      rescue ArgumentError, KeyError
        false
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
