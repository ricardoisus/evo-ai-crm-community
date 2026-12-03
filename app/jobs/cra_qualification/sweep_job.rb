# frozen_string_literal: true

module CraQualification
  class SweepJob < ApplicationJob
    queue_as :scheduled_jobs

    def perform
      CraQualificationSession.where(state: %w[pending inflight waiting move]).find_each do |session|
        Delivery.new(session).call
      rescue StandardError => e
        Rails.logger.warn("[CRA_QUALIFICATION] action failed (#{e.class})")
      end
    end
  end
end
