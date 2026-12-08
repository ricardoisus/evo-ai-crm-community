# frozen_string_literal: true

require 'rails_helper'

# Plan 4, Task 1: behaviours the Typebot automation needs to match the fixed CRA triage.
RSpec.describe 'Automations parity with the fixed CRA triage' do
  let(:instance_id) { LeadAutomations::CraAcquisition::INSTANCE_ID }
  let(:greeting) { 'Mensagem de saudação do WhatsApp Business' }
  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000041',
      provider_config: {
        'instance_name' => 'Synthetic', 'existing_instance_attached' => true, 'attachment_state' => 'active',
        'attached_instance_id' => instance_id, 'cra_qualification_since' => 1.minute.ago.iso8601,
        'cra_qualification_greeting_hashes' => [Digest::SHA256.hexdigest(greeting)]
      }
    )
  end
  let(:inbox) { Inbox.create!(name: 'Synthetic WA', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+5511999990041') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5511999990041') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:actions) { { 'qualificado' => [{ 'type' => 'cra_qualified' }] } }
  let(:status) { 'active' }
  let(:activated_at) { 1.hour.ago }
  let(:automation) do
    Automation.create!(name: 'Synthetic', client: 'synthetic', inbox: inbox, trigger: { 'kind' => 'ad' },
                       typebot_public_id: 'pub-1', status: status, activated_at: activated_at, actions: actions)
  end
  let(:signal) do
    { 'source' => 'ctwa', 'tracking_click_verified' => true, 'provider_message_id' => 'entry-1',
      'inbox_id' => inbox.id, 'instance_id' => instance_id, 'occurred_at' => Time.current.iso8601 }
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
  end

  def entry_message(attrs = {})
    conversation.messages.create!({ inbox: inbox, content: 'Quero saber mais', message_type: :incoming, source_id: 'entry-1',
                                    source: :imported, content_attributes: { 'lead_acquisition' => signal } }.merge(attrs))
  end

  def business_greeting(created_at: Time.current)
    conversation.messages.create!(inbox: inbox, content: greeting, message_type: :outgoing, source_id: SecureRandom.hex,
                                  source: :imported, created_at: created_at, content_attributes: { 'whatsapp_observed' => true })
  end

  def step(texts:, options: nil, commands: [])
    Automations::Typebot::Client::Step.new('tb-1', texts, commands, options, nil)
  end

  describe 'choice options carry a description' do
    let(:options) do
      [{ 'id' => 'aut-x-0', 'title' => 'Militar inativo', 'description' => 'Da reserva ou reformado' },
       { 'id' => 'aut-x-1', 'title' => 'Pensionista de militar', 'description' => '' },
       { 'id' => 'aut-x-2', 'title' => 'Na ativa', 'description' => 'Servidor público ou militar' },
       { 'id' => 'aut-x-3', 'title' => 'Outra situação' }]
    end

    it 'list_rows_carry_the_description_from_the_typebot_option' do
      endpoint, payload = CraQualification::Interaction.choice_request('Qual opção?', options)

      expect(endpoint).to eq('sendList')
      rows = payload[:sections].first[:rows]
      expect(rows[0]).to eq(title: 'Militar inativo', rowId: 'aut-x-0', description: 'Da reserva ou reformado')
      expect(rows[1]).to eq(title: 'Pensionista de militar', rowId: 'aut-x-1')
      expect(rows[2][:description]).to eq('Servidor público ou militar')
      expect(rows[3]).to eq(title: 'Outra situação', rowId: 'aut-x-3')
    end

    it 'buttons_ignore_the_description' do
      endpoint, payload = CraQualification::Interaction.choice_request('Reserva ou reforma?', options.first(2))

      expect(endpoint).to eq('sendButtons')
      expect(payload[:buttons]).to eq([{ type: 'reply', displayText: 'Militar inativo', id: 'aut-x-0' },
                                       { type: 'reply', displayText: 'Pensionista de militar', id: 'aut-x-1' }])
    end

    it 'option_title_over_24_is_refused_on_a_list' do
      list = Array.new(4) { |i| { 'title' => "Opção #{i}", 'description' => '' } }
      list[2]['title'] = 'T' * 25

      expect { automation.validate_options!(list) }.to raise_error(Automations::InvalidOptions, /title too long/)
    end

    it 'a description over 72 characters is refused on a list' do
      list = Array.new(4) { |i| { 'title' => "Opção #{i}", 'description' => 'd' * 72 } }
      expect(automation.validate_options!(list)).to be(true)

      list[1]['description'] = 'd' * 73
      expect { automation.validate_options!(list) }.to raise_error(Automations::InvalidOptions, /description too long/)
    end

    it 'continue_sends_the_original_option_content' do
      content = 'Militar inativo | Da reserva ou reformado'
      session = AutomationSession.create!(
        conversation: conversation, automation: automation, state: 'waiting', token: 'a' * 24, expires_at: 1.day.from_now,
        typebot_session_id: 'tb-1', answers: [],
        options: [{ 'id' => "aut-#{'a' * 24}-0", 'typebot_id' => 'o1', 'title' => 'Militar inativo',
                    'description' => 'Da reserva ou reformado', 'content' => content }]
      )
      tap = conversation.messages.create!(inbox: inbox, content: 'Militar inativo', message_type: :incoming,
                                          source_id: SecureRandom.hex, source: :imported)
      Automations::Gatekeeper.observe(tap, selection: "aut-#{'a' * 24}-0")

      typebot = instance_double(Automations::Typebot::Client)
      allow(Automations::Typebot::Client).to receive(:new).and_return(typebot)
      expect(typebot).to receive(:continue).with('tb-1', content).and_return(step(texts: ['Fim'], commands: [[:result, 'nao_qualificado']]))
      adapter = instance_double(Automations::Channels::Whatsapp, send_text: 'id-1')
      allow(Automations::Channels::Whatsapp).to receive(:new).and_return(adapter)

      Automations::Delivery.new(session.reload).call

      expect(session.reload.state).to eq('done')
    end
  end

  describe 'a card still being created' do
    let(:typebot) { instance_double(Automations::Typebot::Client) }
    let(:adapter) { instance_double(Automations::Channels::Whatsapp, send_text: 'txt-1') }
    let(:session) do
      AutomationSession.create!(conversation: conversation, automation: automation, entry_message: entry_message, state: 'pending',
                                token: SecureRandom.hex(12), expires_at: 1.day.from_now, answers: [])
    end

    before do
      allow(Automations::Typebot::Client).to receive(:new).and_return(typebot)
      allow(typebot).to receive(:start).and_return(step(texts: ['Obrigado!'], commands: [[:result, 'qualificado']]))
      allow(Automations::Channels::Whatsapp).to receive(:new).and_return(adapter)
    end

    it 'a_pending_card_keeps_the_session_in_move_and_retries' do
      allow(CraQualification::Qualifier).to receive(:call).and_return(:pending, :pending, :done)

      Automations::Delivery.new(session).call
      expect(session.reload).to have_attributes(state: 'move', result: 'qualificado')

      Automations::Delivery.new(session).call
      expect(session.reload.state).to eq('move')

      Automations::SweepJob.new.perform
      expect(session.reload).to have_attributes(state: 'done', result: 'qualificado')
      expect(CraQualification::Qualifier).to have_received(:call).exactly(3).times
    end

    it 'a_pending_card_never_resends_or_duplicates_events' do
      allow(CraQualification::Qualifier).to receive(:call).and_return(:pending, :pending, :done)

      3.times { Automations::Delivery.new(session.reload).call }

      expect(adapter).to have_received(:send_text).once
      expect(typebot).to have_received(:start).once
      expect(typebot).not_to receive(:continue)
      expect(CraQualification::Qualifier).to have_received(:call).exactly(3).times
    end

    it 'an_expired_session_waiting_for_the_card_goes_to_a_person' do
      allow(CraQualification::Qualifier).to receive(:call).and_return(:pending)
      Automations::Delivery.new(session).call
      session.reload.update!(expires_at: 1.minute.ago)

      Automations::Delivery.new(session).call

      expect(session.reload.state).to eq('human')
    end

    it 'a_move_session_still_owns_the_conversation_and_ignores_late_taps' do
      allow(CraQualification::Qualifier).to receive(:call).and_return(:pending)
      Automations::Delivery.new(session).call
      expect(session.reload.state).to eq('move')
      expect(AutomationSession.open_sessions).to include(session)
      expect(Automations::Ownership.for(conversation)).to eq(:automation)

      late = conversation.messages.create!(inbox: inbox, content: 'oi de novo', message_type: :incoming,
                                           source_id: SecureRandom.hex, source: :imported)
      Automations::Gatekeeper.observe(late, selection: nil)

      expect(session.reload).to have_attributes(state: 'move', typed_at: nil)
      expect(AutomationSession.where(conversation: conversation).count).to eq(1)
    end
  end

  describe 'the ad trigger follows the rule of the fixed triage' do
    before { automation }

    it 'ad_trigger_requires_the_signal_of_the_entry_message' do
      # The signal belongs to another message: not an entry of this message.
      message = entry_message(source_id: 'another-message')
      Automations::Gatekeeper.observe(message, selection: nil)
      expect(AutomationSession.count).to eq(0)
    end

    it 'ad_trigger_requires_occurred_at_after_activation' do
      signal['occurred_at'] = (activated_at - 1.minute).iso8601
      Automations::Gatekeeper.observe(entry_message, selection: nil)
      expect(AutomationSession.count).to eq(0)
    end

    it 'ad_trigger_accepts_only_a_greeting_before_the_entry' do
      business_greeting(created_at: 30.seconds.ago)
      Automations::Gatekeeper.observe(entry_message, selection: nil)
      expect(AutomationSession.count).to eq(1)
    end

    it 'ad_trigger_refuses_an_old_greeting_or_any_other_prior_message' do
      business_greeting(created_at: 10.minutes.ago)
      Automations::Gatekeeper.observe(entry_message, selection: nil)
      expect(AutomationSession.count).to eq(0)
    end

    it 'ad_trigger_refuses_a_prior_message_that_is_not_a_greeting' do
      conversation.messages.create!(inbox: inbox, content: 'Atendente falando', message_type: :outgoing,
                                    source_id: SecureRandom.hex, source: :imported)
      Automations::Gatekeeper.observe(entry_message, selection: nil)
      expect(AutomationSession.count).to eq(0)
    end

    it 'a test number skips the ad rule, as before' do
      automation.update!(status: 'test', test_numbers: ['5511999990041'])
      signal.clear
      Automations::Gatekeeper.observe(entry_message(content_attributes: {}), selection: nil)
      expect(AutomationSession.count).to eq(1)
    end
  end

  describe 'test mode' do
    let(:status) { 'test' }
    let(:pipeline) do
      Pipeline.create!(name: 'Synthetic', pipeline_type: Pipeline::VALID_TYPES.first,
                       created_by: User.create!(email: 'parity@example.com', name: 'Synthetic'))
    end
    let!(:entry_stage) { PipelineStage.create!(pipeline: pipeline, name: 'Novo lead', position: 1) }
    let!(:qualified_stage) { PipelineStage.create!(pipeline: pipeline, name: 'Pré-qualificado', position: 2) }
    let(:rule) do
      Struct.new(:pipeline_id, :pipeline_stage_id, :owner_id, :title_template, :label_ids) do
        def active? = true
      end.new(pipeline.id, entry_stage.id, nil, 'Lead {{contact_name}}', [])
    end

    it 'test_mode_moves_the_card_and_simulates_the_events' do
      allow(LeadAutomations::CraAcquisition).to receive(:rule_for).and_return(rule)
      allow(Rails.logger).to receive(:info)
      message = entry_message
      allow(WhatsappTracking::DeliveryMode).to receive(:capture_inbox_ids).and_return([inbox.id])
      session = AutomationSession.create!(conversation: conversation, automation: automation, entry_message: message,
                                          state: 'waiting', token: SecureRandom.hex(12), expires_at: 1.hour.from_now)
      expect_any_instance_of(WhatsappTracking::Capture).not_to receive(:call)

      expect(Automations::Actions.run(session, 'qualificado')).to eq(:done)

      expect(PipelineItem.find_by!(pipeline_id: pipeline.id, contact_id: contact.id).pipeline_stage_id).to eq(qualified_stage.id)
      expect(Rails.logger).to have_received(:info)
        .with("[CraQualification::Qualifier] simulated events for conversation #{conversation.id}")
    end
  end
end
