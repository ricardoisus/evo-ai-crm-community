# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Automations end to end' do
  let(:instance_id) { LeadAutomations::CraAcquisition::INSTANCE_ID }
  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000001',
      provider_config: { 'instance_name' => 'Synthetic', 'existing_instance_attached' => true, 'attachment_state' => 'active',
                         'attached_instance_id' => instance_id, 'cra_qualification_since' => 1.minute.ago.iso8601 }
    )
  end
  let(:inbox) { Inbox.create!(name: 'Synthetic WA', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+5511999990001') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5511999990001') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:typebot) { instance_double(Automations::Typebot::Client) }
  let(:status) { 'active' }
  let(:automation) do
    Automation.create!(name: 'Synthetic', client: 'synthetic', inbox: inbox, trigger: { 'kind' => 'ad' },
                       typebot_public_id: 'pub-1', status: status, activated_at: 1.hour.ago,
                       actions: { 'qualificado' => [{ 'type' => 'add_labels', 'labels' => ['qualificado'] }],
                                  'nao_qualificado' => [], 'humano' => [{ 'type' => 'handoff_human' }] })
  end
  let(:signal) do
    { 'source' => 'ctwa', 'tracking_click_verified' => true, 'provider_message_id' => 'entry-1',
      'inbox_id' => inbox.id, 'instance_id' => instance_id, 'occurred_at' => Time.current.iso8601 }
  end

  def step(texts:, options: nil, commands: [])
    Automations::Typebot::Client::Step.new('tb-1', texts, commands, options, nil)
  end

  def entry_message
    conversation.messages.create!(inbox: inbox, content: 'Quero saber mais', message_type: :incoming,
                                  source_id: SecureRandom.hex, source: :imported,
                                  content_attributes: { 'lead_acquisition' => signal })
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
    allow(Automations::Typebot::Client).to receive(:new).and_return(typebot)
    allow(provider).to receive(:send_message).and_return('txt-id')
    allow(provider).to receive(:send_choice).and_return('choice-id')
    automation
  end

  it 'ad_entry_runs_the_whole_flow_with_a_stubbed_typebot' do
    allow(typebot).to receive(:start).with('pub-1')
                                     .and_return(step(texts: %w[Olá Perfil?], options: [{ 'typebot_id' => 'o1', 'title' => 'Militar' },
                                                                                       { 'typebot_id' => 'o2', 'title' => 'Civil' }]))
    allow(typebot).to receive(:continue).with('tb-1', 'Militar')
                                        .and_return(step(texts: ['Obrigado'], commands: [[:result, 'qualificado']]))

    Automations::Gatekeeper.observe(entry_message, selection: nil)
    session = AutomationSession.find_by!(conversation: conversation)
    Automations::SweepJob.new.perform
    expect(session.reload.state).to eq('waiting')
    expect(provider).to have_received(:send_choice).once

    tap_id = session.options.first['id']
    tap = conversation.messages.create!(inbox: inbox, content: 'Militar', message_type: :incoming,
                                        source_id: SecureRandom.hex, source: :imported)
    2.times { Automations::Gatekeeper.observe(tap, selection: tap_id) } # delivered twice
    Automations::SweepJob.new.perform

    session.reload
    expect(session.state).to eq('done')
    expect(session.result).to eq('qualificado')
    expect(typebot).to have_received(:continue).once
    expect(conversation.reload.label_list).to include('qualificado')
  end

  it 'typing_then_waiting_hands_off' do
    allow(typebot).to receive(:start)
      .and_return(step(texts: %w[Olá Perfil?], options: [{ 'typebot_id' => 'o1', 'title' => 'Militar' }]))
    Automations::Gatekeeper.observe(entry_message, selection: nil)
    session = AutomationSession.find_by!(conversation: conversation)
    Automations::SweepJob.new.perform

    typed = conversation.messages.create!(inbox: inbox, content: 'quero falar', message_type: :incoming,
                                          source_id: SecureRandom.hex, source: :imported)
    Automations::Gatekeeper.observe(typed, selection: nil)
    expect(session.reload.typed_at).to be_present

    travel_to(11.minutes.from_now) { Automations::SweepJob.new.perform }
    expect(session.reload.state).to eq('human')
    expect(typebot).not_to have_received(:continue) if typebot.respond_to?(:continue)
  end

  context 'with a draft automation' do
    let(:status) { 'draft' }

    it 'cra_inbox_with_the_old_triage_ignores_a_draft_automation' do
      Automations::Gatekeeper.observe(entry_message, selection: nil)
      expect(AutomationSession.where(conversation: conversation)).to be_empty
      expect(provider).not_to have_received(:send_choice)
    end
  end
end
