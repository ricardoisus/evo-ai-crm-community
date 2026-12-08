# frozen_string_literal: true

class AutomationSession < ApplicationRecord
  STATES = %w[pending inflight waiting done human].freeze
  OPEN_STATES = %w[pending inflight waiting].freeze

  belongs_to :conversation
  belongs_to :automation
  belongs_to :entry_message, class_name: 'Message', optional: true

  validates :state, inclusion: { in: STATES }
  validates :token, presence: true

  scope :open_sessions, -> { where(state: OPEN_STATES) }
end
