# frozen_string_literal: true

module Automations
  module Ai
    # The model could not give a usable answer. The message carries only the reason class or status.
    class Unavailable < StandardError; end
  end
end
