# frozen_string_literal: true

module Automations
  # Conductor: drives one AutomationSession forward.
  #
  # Reliability contract (copied from CraQualification::Delivery):
  #   - Intent recorded BEFORE send: state set to 'inflight' and persisted
  #     before any HTTP call, so stale jobs cannot resend.
  #   - Ambiguous send (provider returns nil): state stays 'inflight'; the
  #     message is NOT resent. After 2 minutes in 'inflight' the session
  #     hands off to human without resending.
  #   - Per-conversation serialization via conversation.lock! inside a
  #     transaction(requires_new: true), same as the CRA pattern.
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
      AutomationSession.transaction(requires_new: true) do
        @conversation.lock!
        @session.reload
        process
      end
    rescue Automations::UnsupportedChannel => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}: #{e.message}")
      handoff(:unsupported_channel)
    rescue StandardError => e
      Rails.logger.warn("[Automations::Delivery] failed (#{e.class})")
    end

    private

    # --- Main dispatch -------------------------------------------------------

    def process
      return if @session.state.in?(%w[done human])
      return handoff(:expired) if @session.expires_at <= Time.current
      return handoff(:wait_timeout) if wait_expired?
      return handle_inflight if @session.state == 'inflight'
      return unless @session.state == 'pending'

      if @session.typebot_session_id.blank?
        start_typebot
      else
        continue_typebot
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
    end

    # --- Typebot start -------------------------------------------------------

    def start_typebot
      step = typebot_client.start(@automation.typebot_public_id)
      @session.update!(typebot_session_id: step.session_id)
      deliver_step(step)
    rescue Automations::Typebot::Unavailable => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}")
      handoff(:typebot_unavailable)
    end

    # --- Typebot continue (pending tap with unsent answer) --------------------

    def continue_typebot
      unsent = unsent_answer
      return unless unsent

      step = typebot_client.continue(@session.typebot_session_id, unsent['answer'])
      mark_answer_sent
      deliver_step(step)
    rescue Automations::Typebot::Unavailable => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}")
      handoff(:typebot_unavailable)
    end

    # --- Deliver a Typebot Step to the lead ----------------------------------

    def deliver_step(step)
      if step.options.nil?
        deliver_end_of_flow(step)
      else
        deliver_question(step)
      end
    end

    def deliver_question(step)
      validate_options!(step.options)
      send_text_balloons(step.texts[0..-2]) # all except the last (the question)
      question = step.texts.last || ''
      options_with_ids = build_options_with_ids(step.options)
      send_question(question, options_with_ids)
    rescue Automations::InvalidOptions => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}: #{e.message}")
      @session.update!(state: 'human')
    end

    def deliver_end_of_flow(step)
      send_text_balloons(step.texts)
      result_key = extract_result(step.commands)
      outcome = Automations::Actions.run(@session, result_key)
      case outcome
      when :done
        @session.update!(state: 'done', result: result_key)
      else # :human
        @session.update!(state: 'human', result: result_key)
      end
    end

    # --- Sending helpers (intent before send) --------------------------------

    def send_text_balloons(texts)
      texts.each do |text|
        next if text.blank?

        @session.update!(state: 'inflight')
        id = channel.send_text(text)
        @session.update!(state: 'pending', provider_id: id) if id.present?
        # nil id: state stays 'inflight' — will NOT be resent
        break if id.nil?
      end
    end

    def send_question(question, options_with_ids)
      @session.update!(state: 'inflight')
      id = channel.send_choice(question, options_with_ids, @session.token)
      return if id.blank?

      @session.update!(
        state: 'waiting',
        provider_id: id,
        options: options_with_ids,
        typed_at: nil
      )
      # nil id: state stays 'inflight' (ambiguous send, not repeated)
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
