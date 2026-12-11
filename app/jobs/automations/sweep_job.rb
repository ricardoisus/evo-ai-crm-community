# frozen_string_literal: true

module Automations
  class SweepJob < ApplicationJob
    queue_as :scheduled_jobs

    def perform
      AutomationSession.where(state: AutomationSession::OPEN_STATES).find_each do |session|
        Delivery.new(session).call
      rescue StandardError => e
        Rails.logger.warn("[Automations::SweepJob] action failed (#{e.class})")
      end
      Automations::AbandonNotice.sweep
    end
  end
end
