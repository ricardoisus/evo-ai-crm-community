# frozen_string_literal: true

module Automations
  # Determines the current owner of a conversation.
  #
  # Returns :human, :automation, :ai_agent, or :none.
  module Ownership
    module_function

    def for(conversation)
      return :human if conversation.assignee_id.present?

      return :automation if AutomationSession.open_sessions.exists?(conversation: conversation)

      if defined?(VetorialAgent::State)
        state = VetorialAgent::State.find_by(conversation: conversation)
        return :ai_agent if state && !state.paused
      end

      :none
    end
  end
end
