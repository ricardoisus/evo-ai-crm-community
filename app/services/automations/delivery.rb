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

    # Right after the ingress commits: the AI waits a few seconds for the rest of the messages; the rest is
    # delivered at once.
    def self.after_ingress(session)
      return unless session.state == 'pending'

      if session.ai_since && session.automation.ai_session?(session)
        Automations::AiTurnJob.set(wait: Automations::Ai::Turn::QUIET).perform_later(session.id)
      else
        new(session).call
      end
    end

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
      return claim_ai_turn if @session.state == 'pending' && @session.ai_since
      return claim_reminder if @session.state == 'waiting'
      return unless @session.state == 'pending'
      return claim_notice if @session.notice.present?

      prepare_claim
    end

    # --- Reminders and notices (Automation#settings) -------------------------

    def claim_reminder
      return claim_ai_reminder if @automation.ai_session?(@session)

      reminder = due_reminder
      return unless reminder

      @session.update!(state: 'inflight')
      { action: :reminder, text: reminder }
    end

    def due_reminder
      index = @session.reminders_sent
      after, text = @automation.reminders[index]
      return unless after && @session.prompt.present?

      base = @session.last_inbound_at || @session.created_at
      text if Time.current >= base + after.seconds
    end

    # --- AI takeover ---------------------------------------------------------

    # The turn runs in its own job; the sweep only recovers one that got lost.
    def claim_ai_turn
      return handoff(:ai_disabled) && nil unless @automation.ai_session?(@session)

      Automations::AiTurnJob.perform_later(@session.id)
      nil
    end

    def claim_ai_reminder
      index = @session.reminders_sent
      return unless ai_reminder_due?(index)

      if !@conversation.open? || @conversation.assignee_id || Authorship.team_wrote_since?(@conversation, @session.created_at)
        @session.update!(state: 'human')
        return
      end

      @session.update!(state: 'inflight')
      { action: :ai_reminder, index: index, inbound: @session.reload.last_inbound_at }
    end

    def ai_reminder_due?(index)
      reminders = @automation.reminders
      return false if @session.ai_facts['farewell_sent'] && reminders.size > 1 && index >= reminders.size - 1

      cfg = @automation.ai_takeover
      Automations::Schedule.due?(index: index, reminders: reminders, base: @session.last_inbound_at || @session.created_at,
                                 last_reminder_at: @session.last_reminder_at, now: Time.current,
                                 quiet: { 'start' => cfg['quiet_start'], 'end' => cfg['quiet_end'] })
    end

    def claim_notice
      notice = @session.notice
      @session.update!(state: 'inflight', notice: nil)
      { action: :notice, notice: notice }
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
               start_typebot.tap do |s|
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
      data = step.respond_to?(:data) ? step.data : {}
      @session.update!(data: @session.data.merge(data)) if data.any?
      { action: :deliver_step, step: step }
    rescue Automations::Typebot::Unavailable => e
      Rails.logger.warn("[Automations::Delivery] #{e.class}")
      handoff(:typebot_unavailable)
      nil
    end

    # --- Send phase: NO lock held, HTTP calls happen here --------------------

    def run_send(claim)
      case claim[:action]
      when :reminder then send_prompt_again(claim[:text], reminder: true)
      when :notice then deliver_notice(claim[:notice])
      when :ai_reminder then Automations::Ai::Reminder.new(@session).deliver(**claim.slice(:index, :inbound))
      else deliver_step(claim[:step])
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

    def deliver_step(step)
      case input_kind_of(step)
      when nil then deliver_end_of_flow(step)
      when 'text' then deliver_text_question(step)
      else deliver_question(step)
      end
    end

    def input_kind_of(step)
      kind = step.respond_to?(:input_kind) ? step.input_kind : nil
      kind || (step.options.nil? ? nil : 'choice')
    end

    def items_of(step)
      items = step.respond_to?(:items) ? step.items : nil
      items || step.texts.map { |text| { 'kind' => 'text', 'text' => text } }
    end

    # --- Deliver a question (balloons + choice) ------------------------------

    def deliver_question(step)
      validate_options!(step.options)
      items = items_of(step)
      last_text = items.rindex { |item| item['kind'] == 'text' }
      question = last_text ? items[last_text]['text'] : ''
      balloons = last_text ? items.reject.with_index { |_item, i| i == last_text } : items
      return unless send_items(balloons)

      options_with_ids = build_options_with_ids(step.options)
      send_question(question, options_with_ids, step)
    end

    # --- Deliver a free-text question: the answer is typed and the Typebot validates it ------

    def deliver_text_question(step)
      items = items_of(step)
      return unless send_items(items)

      question = items.reverse.find { |item| item['kind'] == 'text' }&.dig('text').to_s
      input_id = step.respond_to?(:input_id) ? step.input_id : nil
      persist do
        # Same input block again = the Typebot is repeating the question after an invalid answer, and its balloon is
        # the error message. The reminders must keep re-asking the original question, never quote the error.
        repeated = repeated_input?(input_id) && @session.prompt.present?
        question = @session.prompt if repeated
        @session.update!(state: after_question_state, options: [], input_kind: 'text', prompt: question, input_id: input_id,
                         reminder_question: reminder_question_for(step, repeated), typed_at: nil)
      end
      schedule_ai_turn
    end

    # The person may write while the buttons are still being sent: the AI answers right after them.
    def after_question_state
      @session.ai_since ? 'pending' : 'waiting'
    end

    def schedule_ai_turn
      return unless @session.reload.state == 'pending' && @session.ai_since

      Automations::AiTurnJob.set(wait: Automations::Ai::Turn::QUIET).perform_later(@session.id)
    end

    # The question as it reads inside a reminder. A retry (same input, error balloon) keeps the one already stored.
    def reminder_question_for(step, repeated)
      own = step.respond_to?(:reminder_question) ? step.reminder_question : nil
      own.presence || (repeated ? @session.reminder_question : nil)
    end

    # Reminder texts may carry `{pergunta}`: the question is woven into the sentence. Without a stored conversational
    # form the original question follows the sentence in its own paragraph.
    def reminder_text(intro)
      return [intro, @session.prompt].map(&:to_s).reject(&:blank?).join("\n\n") unless intro.to_s.include?('{pergunta}')

      if @session.reminder_question.present?
        intro.sub('{pergunta}') { @session.reminder_question }
      else
        [intro.sub(/[,:]?\s*\{pergunta\}/, ':'), @session.prompt].map(&:to_s).reject(&:blank?).join("\n\n")
      end
    end

    def repeated_input?(input_id)
      input_id.present? && input_id == @session.input_id && @session.input_kind == 'text'
    end

    # Reminder or a new try after an invalid answer: the current question again, with the same options.
    def send_prompt_again(intro, reminder: false)
      text = reminder_text(intro)
      choice = @session.options.present? && @session.input_kind != 'text'
      id = choice ? channel.send_choice(text, @session.options, @session.token) : channel.send_text(text)
      return if id.blank? # ambiguous send: stays inflight, never repeated

      persist do
        attrs = { state: 'waiting', provider_id: id }
        attrs[:reminders_sent] = @session.reminders_sent + 1 if reminder
        @session.update!(attrs)
      end
    end

    def deliver_notice(notice)
      case notice
      when 'invalid' then send_prompt_again(@automation.invalid_reply_text)
      else
        reply = @automation.human_reply_text
        channel.send_text(reply) if reply
        persist { handoff(notice == 'give_up' ? :invalid_limit : :human_request) }
      end
    end

    # --- Deliver end of flow (texts + actions) -------------------------------

    def deliver_end_of_flow(step)
      send_items(items_of(step)) # an ambiguous last balloon does not hold the CRM actions back (as before)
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

    # Balloons in order. An image directly followed by a text goes out as one message, the text as its caption.
    # Returns false when a send was ambiguous (nil id): the session stays 'inflight' and nothing is resent.
    def send_items(items)
      queue = items.reject { |item| item['kind'] == 'text' && item['text'].blank? }
      until queue.empty?
        item = queue.shift
        id = if item['kind'] == 'image'
               caption = queue.first&.dig('kind') == 'text' ? queue.shift['text'] : nil
               channel.send_image(item['url'], caption)
             else
               channel.send_text(item['text'])
             end
        return false if id.blank?

        persist { @session.update!(provider_id: id, state: 'inflight') }
      end
      true
    end

    def send_question(question, options_with_ids, step = nil)
      id = channel.send_choice(question, options_with_ids, @session.token)
      return if id.blank?

      persist do
        @session.update!(
          state: after_question_state,
          provider_id: id,
          options: options_with_ids,
          input_kind: 'choice',
          prompt: question,
          reminder_question: reminder_question_for(step, false),
          typed_at: nil
        )
      end
      schedule_ai_turn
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

    def start_typebot
      prefilled = prefilled_variables
      prefilled.any? ? typebot_client.start(@automation.typebot_public_id, prefilled) : typebot_client.start(@automation.typebot_public_id)
    end

    # Answers from earlier sessions of the same contact in this automation (e.g. the name), so the flow can skip them.
    def prefilled_variables
      AutomationSession.joins(:conversation)
                       .where(automation_id: @automation.id, conversations: { contact_id: @conversation.contact_id })
                       .where.not(id: @session.id).order(:created_at).pluck(:data)
                       .reduce({}) { |acc, data| acc.merge(data.is_a?(Hash) ? data : {}) }
    end

    # --- Wait expiry ---------------------------------------------------------

    def wait_expired?
      @session.state == 'waiting' &&
        @session.typed_at.present? &&
        Time.current >= @session.typed_at + @automation.wait_seconds
    end

    # --- Inflight timeout (copy of CRA pattern) ------------------------------

    def handle_inflight
      return unless @session.updated_at < INFLIGHT_TIMEOUT.ago

      handoff(:inflight_timeout)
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
