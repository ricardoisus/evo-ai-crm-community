# frozen_string_literal: true

module Automations
  module Ai
    Reply = Struct.new(:situacao, :doenca, :intent, :reply, keyword_init: true)
  end
end
