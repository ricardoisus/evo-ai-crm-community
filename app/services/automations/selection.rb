# frozen_string_literal: true

module Automations
  # Parses an automation option tap from the same four interactive-reply formats
  # that CraQualification::Interaction.selection supports.
  #
  # Format: aut-<24 hex token>-<index 0..29>
  module Selection
    PATTERN = /\Aaut-[0-9a-f]{24}-\d{1,2}\z/

    module_function

    def parse(raw) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
      message = raw[:message]
      return unless message.is_a?(Hash)

      native = message.dig(:interactiveResponseMessage, :nativeFlowResponseMessage, :paramsJson)
      native_id = JSON.parse(native, max_nesting: 4)['id'] if native.is_a?(String) && native.bytesize <= 2048 && native.start_with?('{')
      id = message.dig(:listResponseMessage, :singleSelectReply, :selectedRowId) ||
           message.dig(:buttonsResponseMessage, :selectedButtonId) ||
           message.dig(:templateButtonReplyMessage, :selectedId) || native_id
      id if id.is_a?(String) && id.match?(PATTERN)
    rescue JSON::ParserError, TypeError
      nil
    end
  end
end
