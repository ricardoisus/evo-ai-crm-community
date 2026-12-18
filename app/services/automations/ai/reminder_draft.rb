# frozen_string_literal: true

module Automations
  module Ai
    ReminderDraft = Struct.new(:deliver, :text, keyword_init: true)
  end
end
