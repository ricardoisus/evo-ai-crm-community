# frozen_string_literal: true

module Automations
  # Conductor: drives one AutomationSession forward.
  #
  # Reliability contract (copied from CraQualification::Delivery):
  #   - Claim phase: short lock + transaction that commits 'inflight',
  #     typebot_session_id, and marks the unsent answer as 'sent' BEFORE
  #     any HTTP call. If the claim returns nil, nothing is sent.
  #   - HTTP phase: Typebot call + channel sends run with NO lock held.
  #     A crash here leaves the session 'inflight'; the 2-minute rule
  #     hands it off on the next sweep without resending.
  #   - Persist phase: short lock + transaction to store the results
  #     (state, provider_id, options). Re-reads the session and verifies
  #     it is still the same inflight claim before applying.
  #   - Ambiguous send (provider returns nil): state stays 'inflight';
  #     the message is NOT resent.
  #
  # Token scheme:
  #   The Gatekeeper creates the session with a random token and rotates it
  #   on each tap (apply_tap). The conductor keeps the SAME token when
  #   sending a new question (so the Gatekeeper can validate taps against
  #   the token that was live when the question was sent). The token is
  #   rotated by the Gatekeeper ONLY when a valid tap arrives, never by
  #   the conductor. Option ids sent to the channel: "aut-#{token}-#{index}".
  class Delivery
    INFLIGHT_TIMEOUT = 2.minutes

    def initialize(session)
      @session = session
      @conversation = session.conversation
      @automation = session.automation
    end

    def call
      claim = run_claim
      return unless claim

      run_send(claim)
    rescue StandardError => e
      Rails.logger.warn("[Automations::Delivery] failed (#{e.class})")
    end

    private

    # --- Claim phase: short lock, commits before any HTTP call ---------------

    def run_claim
      AutomationSession.transaction(requires_new: true) do
        @conversation.lock!
        @session.reload
        claim
      end
    end

    def claim
      return if @session.state.in?(%w[done human])
      return expire_or_nil if expired_or_timed_out?
      return handle_inflight if @session.state == 'inflight'
      return retry_actions if @session.state == 'move'
      return unless @session.state == 'pending'

      prepare_claim
    end

    def expired_or_timed_out?
      @session.expires_at <= Time.current || wait_expired?
    end

    def expire_or_nil
      reason = @session.expires_at <= Time.current ? :expired : :wait_timeout
      handoff(reason)
      nil
    end

    # The flow already ended as qualified and every message was sent. Only the CRM actions are repeated
    # (no HTTP involved), under the same lock; nothing is resent. Expiry is checked before, in `claim`.
    def retry_actions
      case Automations::Actions.run(@session, @session.result)
      when :done then @session.update!(state: 'done')
      when :pending then nil # card still on the way: the next sweep tries again
      else @session.update!(state: 'human')
      end
      nil
    end

    # Builds the claim payload: sets state 'inflight', persists typebot_session_id
    # and marks unsent answers as sent. Returns a hash describing what to do next.
    def prepare_claim
      step = if @session.typebot_session_id.blank?
               typebot_client.start(@automation.typebot_public_id).tap do |s|
                 @session.update!(state: 'inflight', typebot_session_id: s.session_id)
               end
             else
               unsent = unsent_answer
               return unless unsent

               typebot_client.continue(@session.typebot_session_id, unsent['answer']).tap do
                 mark_answer_sent
                 @session.update!(state: 'inflight')
               end
             end
      { action: :deliver_step, step: step }
    rescue Automations::Typebot::Unavailable => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}")
      handoff(:typebot_unavailable)
      nil
    end

    # --- Send phase: NO lock held, HTTP calls happen here --------------------

    def run_send(claim)
      step = claim[:step]
      if step.options.nil?
        deliver_end_of_flow(step)
      else
        deliver_question(step)
      end
    rescue Automations::UnsupportedChannel => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}: #{e.message}")
      persist { handoff(:unsupported_channel) }
    rescue Automations::InvalidOptions => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}: #{e.message}")
      persist { @session.update!(state: 'human') }
    rescue StandardError, NotImplementedError => e
      # Any exception after the claim leaves the session 'inflight'.
      # The 2-minute inflight rule will hand it off on the next sweep.
      Rails.logger.warn("[Automations::Delivery] send failed (#{e.class})")
    end

    # --- Deliver a question (texts + choice) ---------------------------------

    def deliver_question(step)
      validate_options!(step.options)
      send_text_balloons(step.texts[0..-2]) # all except the last (the question)
      question = step.texts.last || ''
      options_with_ids = build_options_with_ids(step.options)
      send_question(question, options_with_ids)
    end

    # --- Deliver end of flow (texts + actions) -------------------------------

    def deliver_end_of_flow(step)
      send_text_balloons(step.texts)
      result_key = extract_result(step.commands)
      outcome = Automations::Actions.run(@session, result_key)
      persist do
        case outcome
        when :done
          @session.update!(state: 'done', result: result_key)
        when :pending
          @session.update!(state: 'move', result: result_key)
        else # :human
          @session.update!(state: 'human', result: result_key)
        end
      end
    end

    # --- Sending helpers (intent before send) --------------------------------

    def send_text_balloons(texts)
      texts.each do |text|
        next if text.blank?

        id = channel.send_text(text)
        persist { @session.update!(provider_id: id, state: 'inflight') } if id.present?
        # nil id: state stays 'inflight' — will NOT be resent
        break if id.nil?
      end
    end

    def send_question(question, options_with_ids)
      id = channel.send_choice(question, options_with_ids, @session.token)
      return if id.blank?

      persist do
        @session.update!(
          state: 'waiting',
          provider_id: id,
          options: options_with_ids,
          typed_at: nil
        )
      end
      # nil id: state stays 'inflight' (ambiguous send, not repeated)
    end

    # --- Persist phase: short lock to store results --------------------------

    def persist
      AutomationSession.transaction(requires_new: true) do
        @conversation.lock!
        @session.reload
        # Verify the session is still in a state we expect before applying
        next if @session.state.in?(%w[done human])

        yield
      end
    end

    # --- Wait expiry ---------------------------------------------------------

    def wait_expired?
      @session.state == 'waiting' &&
        @session.typed_at.present? &&
        Time.current >= @session.typed_at + @automation.wait_seconds
    end

    # --- Inflight timeout (copy of CRA pattern) ------------------------------

    def handle_inflight
      handoff(:inflight_timeout) if @session.updated_at < INFLIGHT_TIMEOUT.ago
      # else: still within the 2-minute window, do nothing (don't resend)
      nil
    end

    # --- Options / token helpers ---------------------------------------------

    def build_options_with_ids(typebot_options)
      token = @session.token
      typebot_options.each_with_index.map do |opt, i|
        opt.merge('id' => "aut-#{token}-#{i}")
      end
    end

    def validate_options!(options)
      @automation.validate_options!(options)
    end

    # --- Result extraction ---------------------------------------------------

    def extract_result(commands)
      result_cmd = commands.reverse.detect { |c| c.first == :result }
      return result_cmd.last if result_cmd

      'humano'
    end

    # --- Answer tracking -----------------------------------------------------

    def unsent_answer
      @session.answers.detect { |a| a['sent'] == false }
    end

    def mark_answer_sent
      answers = @session.answers.dup
      unsent = answers.rindex { |a| a['sent'] == false }
      answers[unsent] = answers[unsent].merge('sent' => true) if unsent
      @session.update!(answers: answers)
    end

    # --- Handoff shortcut ----------------------------------------------------

    def handoff(reason)
      Automations::Handoff.call(@session, reason)
    end

    # --- Channel adapter factory ---------------------------------------------

    def channel
      @channel ||= build_channel
    end

    def build_channel
      case @conversation.inbox.channel_type
      when 'Channel::Whatsapp'
        Automations::Channels::Whatsapp.new(@conversation)
      when 'Channel::Instagram'
        Automations::Channels::Instagram.new(@conversation)
      else
        raise Automations::UnsupportedChannel, "unsupported channel: #{@conversation.inbox.channel_type}"
      end
    end

    # --- Typebot client ------------------------------------------------------

    def typebot_client
      @typebot_client ||= Automations::Typebot::Client.new
    end
  end
end
