# frozen_string_literal: true

require 'rails_helper'

# Incon (11/12/2026): aviso único quando o lead não conclui e é claramente desqualificado (silêncio, confusão, respostas
# inválidas ou expiração). O receptor (n8n) decide o que as respostas até ali significam.
RSpec.describe Automations::AbandonNotice do
  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000019',
      provider_config: { 'instance_name' => 'incon-like', 'existing_instance_attached' => true,
                         'attachment_state' => 'active', 'attached_instance_id' => 'not-the-cra' }
    )
  end
  let(:inbox) { Inbox.create!(name: 'Generic WA', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Lead sintético', phone_number: '+5547999990002') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5547999990002') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox, created_at: 3.days.ago) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:abandon) { { 'url' => 'https://n8n.example.com/abandono', 'token' => 'segredo', 'after_seconds' => 43_200, 'signals_limit' => 3 } }
  let(:automation) do
    Automation.create!(name: 'Incon', client: 'incon', inbox: inbox, trigger: { 'kind' => 'ad' },
                       typebot_public_id: 'incon-pub', status: 'active', activated_at: 1.day.ago, expiry_seconds: 7.days.to_i,
                       settings: { 'new_click_restarts' => true, 'idle_expiry' => true, 'abandon_webhook' => abandon })
  end
  let(:requests) { [] }

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
    allow(HTTParty).to receive(:post) { |url, opts| requests << [url, opts]; instance_double(HTTParty::Response, code: 200) }
    automation
  end

  def ad_message
    id = SecureRandom.hex
    conversation.messages.create!(
      inbox: inbox, content: 'Olá, vi o anúncio', message_type: :incoming, source: :imported, source_id: id,
      content_attributes: { 'lead_acquisition' => { 'source' => 'ctwa', 'ctwa_clid' => 'clid-1', 'provider_message_id' => id,
                                                     'ad_source_id' => '120001', 'occurred_at' => Time.current.iso8601(6) } }
    )
  end

  def incoming(content)
    conversation.messages.create!(inbox: inbox, content: content, message_type: :incoming, source: :imported, source_id: SecureRandom.hex)
  end

  def open_session
    Automations::Gatekeeper.observe(ad_message, selection: nil).tap do |s|
      s.update!(state: 'waiting', prompt: 'Qual a sua posição?', input_kind: 'choice', options: [{ 'title' => 'x' }],
                data: { 'posicao' => 'Sou representante ou revendedor(a) de uma marca', 'nome' => 'Maria' })
    end
  end

  def body = JSON.parse(requests.last[1][:body])

  it 'nothing_happens_without_the_setting' do
    automation.update!(settings: { 'new_click_restarts' => true, 'idle_expiry' => true })
    session = open_session
    session.update!(last_inbound_at: 2.days.ago)
    described_class.sweep
    expect(requests).to be_empty
  end

  it 'quiet_lead_gets_one_notice_with_answers_so_far' do
    session = open_session
    session.update!(last_inbound_at: 13.hours.ago)
    described_class.sweep
    described_class.sweep
    expect(requests.size).to eq(1)
    expect(requests.last[0]).to eq('https://n8n.example.com/abandono')
    expect(requests.last[1][:headers]['X-Automation-Token']).to eq('segredo')
    expect(body).to include('event' => 'automation.abandoned', 'reason' => 'idle', 'session_id' => session.id)
    expect(body['data']['posicao']).to start_with('Sou representante')
    expect(body['contact']['phone']).to eq(contact.reload.phone_number.delete('+'))
    expect(body['ad']['ctwa_clid']).to eq('clid-1')
    expect(session.reload.abandon_notified_at).to be_present
  end

  it 'a_lead_inside_the_reminder_window_is_not_notified' do
    session = open_session
    session.update!(last_inbound_at: 5.hours.ago)
    described_class.sweep
    expect(requests).to be_empty
  end

  it 'media_and_confusion_count_and_the_limit_notifies_at_once' do
    session = open_session
    Automations::Gatekeeper.observe(incoming(''), selection: nil)
    Automations::Gatekeeper.observe(incoming('Não estou entendendo, de onde você veio?'), selection: nil)
    expect(session.reload.signals).to eq('media' => 1, 'confusion' => 1)
    described_class.sweep
    expect(requests).to be_empty
    Automations::Gatekeeper.observe(incoming('como assim?'), selection: nil)
    described_class.sweep
    expect(body).to include('reason' => 'signals', 'signals' => { 'media' => 1, 'confusion' => 2 })
  end

  it 'the_text_of_the_lead_is_never_stored_in_signals' do
    session = open_session
    Automations::Gatekeeper.observe(incoming('quem é você? meu cpf 123'), selection: nil)
    expect(session.reload.signals.to_json).not_to include('cpf')
  end

  it 'sessions_that_ended_by_invalid_answers_are_notified_once' do
    session = open_session
    session.update!(state: 'human', result: 'handoff:invalid_limit')
    described_class.sweep
    expect(body['reason']).to eq('invalid_limit')
    expect(session.reload.abandon_notified_at).to be_present
  end

  it 'a_person_taking_over_or_a_finished_flow_is_never_notified' do
    session = open_session
    session.update!(state: 'human', result: nil, last_inbound_at: 2.days.ago)
    described_class.sweep
    session.update!(state: 'done', result: 'cadastro')
    described_class.sweep
    expect(requests).to be_empty
  end

  it 'a_server_error_is_retried_and_stops_after_the_limit' do
    allow(HTTParty).to receive(:post).and_return(instance_double(HTTParty::Response, code: 503))
    session = open_session
    session.update!(last_inbound_at: 13.hours.ago)
    7.times { described_class.sweep }
    expect(session.reload.abandon_tries).to eq(described_class::MAX_TRIES)
    expect(HTTParty).to have_received(:post).exactly(described_class::MAX_TRIES).times
  end

  it 'a_refusal_is_not_repeated' do
    allow(HTTParty).to receive(:post).and_return(instance_double(HTTParty::Response, code: 403))
    session = open_session
    session.update!(last_inbound_at: 13.hours.ago)
    3.times { described_class.sweep }
    expect(HTTParty).to have_received(:post).once
  end

  it 'settings_are_validated' do
    automation.settings = { 'abandon_webhook' => { 'url' => 'http://x', 'after_seconds' => 10, 'signals_limit' => 99 } }
    expect(automation).not_to be_valid
    expect(automation.errors[:settings].join).to include('https', 'after_seconds', 'signals_limit')
  end
end
