# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Handoff do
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
  let(:automation) do
    Automation.create!(
      name: 'Synthetic', client: 'synthetic', inbox: inbox,
      trigger: { 'kind' => 'ad' }, typebot_public_id: 'typebot-1',
      priority: 100, status: 'active', activated_at: 1.hour.ago,
      actions: { 'qualificado' => [{ 'type' => 'add_labels', 'labels' => ['vip'] }] }
    )
  end
  let(:session) do
    AutomationSession.create!(
      conversation: conversation, automation: automation, state: 'waiting',
      token: SecureRandom.hex(12), expires_at: 1.day.from_now, answers: []
    )
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
  end

  it 'sets the session to human state and stores the reason' do
    result = described_class.call(session, :wait_timeout)

    session.reload
    expect(session.state).to eq('human')
    expect(session.result).to eq('handoff:wait_timeout')
    expect(result).to eq(:human)
  end

  it 'does not send any message to the lead' do
    expect(provider).not_to receive(:send_text_message)
    expect(provider).not_to receive(:send_choice)

    described_class.call(session, :typebot_unavailable)
  end
end
