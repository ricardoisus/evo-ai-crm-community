# frozen_string_literal: true

module Automations
  # One webhook per session for a lead that did not finish and is clearly not going to: the lead went quiet for
  # `after_seconds` (after all reminders), showed `signals_limit` confusion hints, or the flow ended by invalid answers
  # or expiry. The receiver (n8n) decides what the answers so far mean. Once only: `abandon_notified_at` is set before
  # the call; a connection error/429/5xx clears it so the next sweep retries (up to MAX_TRIES). Never sends anything
  # to the lead.
  class AbandonNotice
    MAX_TRIES = 5
    TERMINAL = %w[handoff:expired handoff:invalid_limit handoff:wait_timeout].freeze
    OPEN_WAITING = %w[waiting pending].freeze
    WINDOW = 8.days

    def self.sweep
      Automation.where(status: %w[active test]).find_each do |automation|
        cfg = automation.abandon_webhook
        next unless cfg

        candidates(automation).find_each do |session|
          new(session, cfg).call
        rescue StandardError => e
          Rails.logger.warn("[Automations::AbandonNotice] failed (#{e.class})")
        end
      end
    end

    def self.candidates(automation)
      automation.automation_sessions.where(abandon_notified_at: nil).where('abandon_tries < ?', MAX_TRIES)
                .where('automation_sessions.created_at > ?', WINDOW.ago)
                .where(state: OPEN_WAITING + %w[inflight human])
    end

    def initialize(session, cfg)
      @session = session
      @cfg = cfg
    end

    def call
      reason = reason_due
      return unless reason && claim

      outcome = Webhook.call(@session, @cfg, reason, event: 'automation.abandoned', extra: extra(reason))
      release if outcome == :pending
    end

    private

    def reason_due
      return @session.result.to_s.delete_prefix('handoff:') if @session.state == 'human' && TERMINAL.include?(@session.result)
      return unless @session.state.in?(OPEN_WAITING + %w[inflight])
      return 'signals' if LeadSignals.total(@session) >= @cfg['signals_limit']

      'idle' if @session.state == 'waiting' && idle_seconds >= @cfg['after_seconds']
    end

    def idle_seconds
      (Time.current - (@session.last_inbound_at || @session.created_at)).to_i
    end

    def claim
      AutomationSession.transaction(requires_new: true) do
        @session.conversation.lock!
        @session.reload
        next false if @session.abandon_notified_at.present? || @session.abandon_tries >= MAX_TRIES

        @session.update!(abandon_notified_at: Time.current, abandon_tries: @session.abandon_tries + 1)
        true
      end
    end

    def release
      @session.update!(abandon_notified_at: nil)
    end

    def extra(reason)
      { 'reason' => reason, 'signals' => @session.signals || {}, 'idle_seconds' => idle_seconds,
        'invalid_count' => @session.invalid_count, 'reminders_sent' => @session.reminders_sent }
    end
  end
end
