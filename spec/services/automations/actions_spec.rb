# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Actions do
  let(:channel) do
    Channel::Whatsapp.new(provider: 'evolution', phone_number: '+15550000031', provider_config: { 'instance_name' => 'Synthetic' })
  end
  let(:inbox) do
    channel.save!(validate: false)
    Inbox.create!(name: 'Synthetic WA', channel: channel, enable_auto_assignment: false)
  end
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+15550000032') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '15550000032') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:pipeline) do
    Pipeline.create!(name: 'Synthetic', pipeline_type: Pipeline::VALID_TYPES.first,
                     created_by: User.create!(email: 'actions@example.com', name: 'Synthetic'))
  end
  let!(:first_stage) { PipelineStage.create!(pipeline: pipeline, name: 'Novo', position: 1) }
  let!(:target_stage) { PipelineStage.create!(pipeline: pipeline, name: 'Alvo', position: 2) }
  let!(:other_stage) { PipelineStage.create!(pipeline: pipeline, name: 'Outra', position: 3) }
  let(:status) { 'active' }
  let(:actions) { {} }
  let(:automation) do
    Automation.create!(name: 'Synthetic', client: 'synthetic', inbox: inbox, status: status,
                       trigger: { 'kind' => 'first_message' }, typebot_public_id: 'typebot-1', actions: actions)
  end
  let(:session) do
    AutomationSession.create!(conversation: conversation, automation: automation, token: SecureRandom.hex(8), state: 'waiting',
                              expires_at: 1.hour.from_now)
  end

  before { allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config) }

  def create_card(stage)
    card = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, contact: contact, primary_contact: contact)
    card.deal_conversations.create!(conversation: conversation)
    card
  end

  describe 'move_to_stage' do
    let(:actions) { { 'qualificado' => [{ 'type' => 'move_to_stage', 'stage_id' => target_stage.id }] } }

    it 'moves the open card to the stage' do
      card = create_card(first_stage)

      expect(described_class.run(session, 'qualificado')).to eq(:done)
      expect(card.reload.pipeline_stage_id).to eq(target_stage.id)
    end

    it 'leaves a card the team already moved where it is' do
      card = create_card(other_stage)

      expect(described_class.run(session, 'qualificado')).to eq(:done)
      expect(card.reload.pipeline_stage_id).to eq(other_stage.id)
    end
  end

  it 'applies the labels to the conversation' do
    automation.update!(actions: { 'qualificado' => [{ 'type' => 'add_labels', 'labels' => %w[cra quente] }] })

    expect(described_class.run(session, 'qualificado')).to eq(:done)
    expect(conversation.reload.label_list).to match_array(%w[cra quente])
  end

  describe 'cra_qualified' do
    let(:actions) { { 'qualificado' => [{ 'type' => 'cra_qualified' }] } }

    it 'calls the Qualifier and returns done' do
      expect(CraQualification::Qualifier).to receive(:call)
        .with(conversation: conversation, entry_message: session.entry_message, simulate_events: false).and_return(:done)

      expect(described_class.run(session, 'qualificado')).to eq(:done)
    end

    it 'simulates the events in test mode' do
      automation.update!(status: 'test')
      expect(CraQualification::Qualifier).to receive(:call).with(hash_including(simulate_events: true)).and_return(:done)

      described_class.run(session, 'qualificado')
    end

    it 'returns pending when the card is still being created' do
      allow(CraQualification::Qualifier).to receive(:call).and_return(:pending)

      expect(described_class.run(session, 'qualificado')).to eq(:pending)
    end

    it 'returns human when the Qualifier hands off' do
      allow(CraQualification::Qualifier).to receive(:call).and_return(:handoff)

      expect(described_class.run(session, 'qualificado')).to eq(:human)
    end
  end

  it 'returns human for handoff_human' do
    automation.update!(actions: { 'humano' => [{ 'type' => 'handoff_human' }] })

    expect(described_class.run(session, 'humano')).to eq(:human)
  end

  it 'returns human for an unknown action' do
    # Skips the validation that rejects unknown types.
    automation.update_columns(actions: { 'qualificado' => [{ 'type' => 'explode' }] }) # rubocop:disable Rails/SkipsModelValidations

    expect(described_class.run(session, 'qualificado')).to eq(:human)
  end

  it 'returns done when the result has no actions' do
    expect(described_class.run(session, 'nao_qualificado')).to eq(:done)
  end

  it 'returns human and logs only the class when an action raises' do
    automation.update!(actions: { 'qualificado' => [{ 'type' => 'cra_qualified' }] })
    allow(CraQualification::Qualifier).to receive(:call).and_raise(StandardError, 'lead secret text')
    allow(Rails.logger).to receive(:warn)

    expect(described_class.run(session, 'qualificado')).to eq(:human)
    expect(Rails.logger).to have_received(:warn).with(satisfy { |m| m.include?('StandardError') && m.exclude?('secret') })
  end
end
