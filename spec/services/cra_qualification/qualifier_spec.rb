# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CraQualification::Qualifier do
  let(:channel) do
    Channel::Whatsapp.new(provider: 'evolution', phone_number: '+15550000021',
                          provider_config: { 'instance_name' => 'Synthetic',
                                             'attached_instance_id' => LeadAutomations::CraAcquisition::INSTANCE_ID })
  end
  let(:inbox) do
    channel.save!(validate: false)
    Inbox.create!(name: 'Synthetic CRA', channel: channel, enable_auto_assignment: false)
  end
  let(:contact) { Contact.create!(name: 'Synthetic lead', phone_number: '+15550000022') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '15550000022') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:pipeline) do
    Pipeline.create!(name: 'Synthetic', pipeline_type: Pipeline::VALID_TYPES.first,
                     created_by: User.create!(email: 'qualifier@example.com', name: 'Synthetic'))
  end
  let!(:entry_stage) { PipelineStage.create!(pipeline: pipeline, name: 'Novo lead', position: 1) }
  let!(:qualified_stage) { PipelineStage.create!(pipeline: pipeline, name: 'Pré-qualificado', position: 2) }
  let(:rule) do
    Struct.new(:pipeline_id, :pipeline_stage_id, :owner_id, :title_template, :label_ids) do
      def active? = true
    end.new(pipeline.id, entry_stage.id, nil, 'Lead {{contact_name}}', [])
  end
  let(:signal) do
    { 'source' => 'ctwa', 'tracking_click_verified' => true, 'provider_message_id' => 'wamid.1',
      'instance_id' => LeadAutomations::CraAcquisition::INSTANCE_ID }
  end
  let(:entry_message) do
    conversation.messages.create!(inbox: inbox, content: 'oi', message_type: :incoming, source_id: 'wamid.1',
                                  content_attributes: { 'lead_acquisition' => signal })
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow(LeadAutomations::CraAcquisition).to receive(:rule_for).and_return(rule)
    allow(Rails.logger).to receive(:info)
  end

  # After the entry message exists, so its own capture is not counted.
  def track_events
    entry_message
    allow(WhatsappTracking::DeliveryMode).to receive(:capture_inbox_ids).and_return([inbox.id])
  end

  def card
    PipelineItem.find_by!(pipeline_id: pipeline.id, contact_id: contact.id)
  end

  it 'creates the card and moves it to the qualified stage, dispatching the events' do
    track_events
    expect_any_instance_of(WhatsappTracking::Capture).to receive(:call)

    expect(described_class.call(conversation: conversation, entry_message: entry_message)).to eq(:done)
    expect(card.pipeline_stage_id).to eq(qualified_stage.id)
  end

  it 'moves the card but does not dispatch events when simulating' do
    track_events
    expect_any_instance_of(WhatsappTracking::Capture).not_to receive(:call)

    result = described_class.call(conversation: conversation, entry_message: entry_message, simulate_events: true)

    expect(result).to eq(:done)
    expect(card.pipeline_stage_id).to eq(qualified_stage.id)
    expect(Rails.logger).to have_received(:info)
      .with("[CraQualification::Qualifier] simulated events for conversation #{conversation.id}")
  end

  it 'hands off when the message has no ad signal' do
    entry_message.update!(content_attributes: {})

    expect(described_class.call(conversation: conversation, entry_message: entry_message)).to eq(:handoff)
  end
end
