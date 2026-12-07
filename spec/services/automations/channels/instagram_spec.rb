# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Channels::Instagram do
  describe '#send_choice' do
    it 'raises NotImplementedError (Task 8)' do
      # We only need a minimal adapter to test the interface contract
      conversation = instance_double(Conversation)
      adapter = described_class.allocate
      adapter.instance_variable_set(:@conversation, conversation)

      expect { adapter.send_choice('Pick one', [], 'token') }.to raise_error(NotImplementedError, /Task 8/)
    end
  end
end
