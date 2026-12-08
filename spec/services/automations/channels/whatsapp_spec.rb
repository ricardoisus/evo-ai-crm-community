# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Channels::Whatsapp do
  subject { described_class.new(conversation) }

  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000001',
      provider_config: {
        'instance_name' => 'Synthetic', 'existing_instance_attached' => true, 'attachment_state' => 'active',
        'attached_instance_id' => 'test', 'cra_qualification_since' => 1.minute.ago.iso8601
      }
    )
  end
  let(:inbox) { Inbox.create!(name: 'Synthetic WA', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+5511999990001') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5511999990001') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
  end

  describe '#send_text' do
    it 'sends a text message via Evolution and returns the provider id' do
      allow(provider).to receive(:send_message).and_return('msg-id-1')
      result = subject.send_text('Hello')

      expect(result).to eq('msg-id-1')
    end

    it 'creates an outgoing Message with automation content_attributes' do
      allow(provider).to receive(:send_message).and_return('msg-id-2')
      subject.send_text('Hello lead')

      msg = conversation.messages.find_by(source_id: 'msg-id-2')
      expect(msg).to be_present
      expect(msg.message_type).to eq('outgoing')
      expect(msg.content_attributes['automation']).to be(true)
      expect(msg.content_attributes['whatsapp_observed']).to be(true)
    end

    it 'returns nil when provider returns nil (message stays without source_id)' do
      allow(provider).to receive(:send_message).and_return(nil)
      result = subject.send_text('Hello')

      expect(result).to be_nil
      # The message is created before the send (intent before send pattern)
      # but stays without source_id on ambiguous delivery
      expect(conversation.messages.count).to eq(1)
      expect(conversation.messages.first.source_id).to be_nil
    end
  end

  describe '#send_choice' do
    let(:token) { SecureRandom.hex(12) }
    let(:options) do
      [
        { 'id' => "aut-#{token}-0", 'title' => 'Yes', 'typebot_id' => 'tb-1' },
        { 'id' => "aut-#{token}-1", 'title' => 'No', 'typebot_id' => 'tb-2' }
      ]
    end

    it 'sends via send_choice on the provider and returns the provider id' do
      allow(provider).to receive(:send_choice).and_return('choice-id-1')
      result = subject.send_choice('Pick one', options, token)

      expect(result).to eq('choice-id-1')
      expect(provider).to have_received(:send_choice).with('5511999990001', 'Pick one', options)
    end

    it 'creates an outgoing Message with automation content_attributes' do
      allow(provider).to receive(:send_choice).and_return('choice-id-2')
      subject.send_choice('Pick one', options, token)

      msg = conversation.messages.find_by(source_id: 'choice-id-2')
      expect(msg).to be_present
      expect(msg.content_attributes['automation']).to be(true)
    end

    it 'returns nil but keeps the message record when provider returns nil' do
      allow(provider).to receive(:send_choice).and_return(nil)
      result = subject.send_choice('Pick one', options, token)

      expect(result).to be_nil
      # The message is created before the send (intent before send pattern)
      # so the echo dedup works even on ambiguous delivery.
      msg = conversation.messages.where(message_type: :outgoing).last
      expect(msg).to be_present
      expect(msg.content_attributes['automation']).to be(true)
      expect(msg.source_id).to be_nil
    end
  end
end
