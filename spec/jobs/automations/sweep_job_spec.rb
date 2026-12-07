# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::SweepJob, type: :job do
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

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
  end

  it 'is enqueued on the scheduled_jobs queue' do
    expect(described_class.new.queue_name).to eq('scheduled_jobs')
  end

  it 'calls Delivery for each open session' do
    session = AutomationSession.create!(
      conversation: conversation, automation: automation, state: 'pending',
      token: SecureRandom.hex(12), expires_at: 1.day.from_now, answers: []
    )

    delivery = instance_double(Automations::Delivery, call: nil)
    allow(Automations::Delivery).to receive(:new).with(session).and_return(delivery)

    described_class.new.perform

    expect(delivery).to have_received(:call)
  end

  it 'skips done and human sessions' do
    AutomationSession.create!(
      conversation: conversation, automation: automation, state: 'done',
      token: SecureRandom.hex(12), expires_at: 1.day.from_now, answers: [], result: 'qualificado'
    )

    expect(Automations::Delivery).not_to receive(:new)
    described_class.new.perform
  end

  it 'rescues errors per session and continues' do
    s1 = AutomationSession.create!(
      conversation: conversation, automation: automation, state: 'pending',
      token: SecureRandom.hex(12), expires_at: 1.day.from_now, answers: []
    )

    delivery = instance_double(Automations::Delivery)
    allow(Automations::Delivery).to receive(:new).with(s1).and_return(delivery)
    allow(delivery).to receive(:call).and_raise(RuntimeError, 'boom')

    expect { described_class.new.perform }.not_to raise_error
  end
end
