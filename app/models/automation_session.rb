# frozen_string_literal: true

class AutomationSession < ApplicationRecord
  # 'move': the flow finished as qualified but the CRM card does not exist yet; the sweep retries the actions.
  STATES = %w[pending inflight waiting move done human].freeze
  OPEN_STATES = %w[pending inflight waiting move].freeze

  belongs_to :conversation
  belongs_to :automation
  belongs_to :entry_message, class_name: 'Message', optional: true

  validates :state, inclusion: { in: STATES }
  validates :token, presence: true

  scope :open_sessions, -> { where(state: OPEN_STATES) }
end
