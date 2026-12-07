# frozen_string_literal: true

module Automations
  # Minimal handoff: marks the session as human and stores the reason.
  # Does NOT send any message to the lead or assign an agent.
  # Task 9 extends this with AI handoff and agent assignment.
  class Handoff
    def self.call(session, reason)
      session.update!(state: 'human', result: "handoff:#{reason}")
      :human
    end
  end
end
