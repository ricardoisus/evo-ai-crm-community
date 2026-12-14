# frozen_string_literal: true

module Automations
  class AiTurnJob < ApplicationJob
    queue_as :medium

    def perform(session_id)
      session = AutomationSession.find_by(id: session_id)
      Automations::Ai::Turn.new(session).call if session
    end
  end
end
