# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Api::V1::WhatsappTrackingController, type: :controller do
  let(:user) { User.create!(email: 'admin-tracking@example.com', name: 'Tracking administrator') }
  let(:inbox) { whatsapp_inbox('+15550000001') }
  let(:other_inbox) { whatsapp_inbox('+15550000002') }
  let(:unsupported_inbox) { whatsapp_inbox('+15550000003', instance: SecureRandom.uuid) }
  let(:destination) do
    WhatsappTrackingDestination.create!(inbox: inbox, name: 'Web', dataset_id: WhatsappTracking::CraConversion::WEBSITE_DATASET,
                                        credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
  end
  let(:draft) do
    { trigger: 'message_received', frequency: 'contact', event_name: 'Lead', destination_id: destination.id, mode: 'test',
      text: { operator: 'contains', value: 'Olá' } }
  end

  before do
    allow(user).to receive(:administrator?).and_return(true)
    allow(controller).to receive(:authenticate_request!) do
      Current.user = user
      Current.service_authenticated = true
    end
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
  end

  after { Current.reset }

  it 'creates, simulates, publishes and pauses a draft within the selected inbox' do
    post :create_rule, params: { inbox_id: inbox.id, name: 'CRA site', draft: draft }, as: :json
    expect(response).to have_http_status(:created)
    rule = WhatsappTrackingRule.sole

    post :simulate, params: { inbox_id: inbox.id, id: rule.id, event: { text: '  OLÁ equipe  ' } }, as: :json
    expect(response.parsed_body.dig('data', 'result')).to eq('matched')

    post :publish, params: { inbox_id: inbox.id, id: rule.id, lock_version: rule.lock_version }, as: :json
    expect(response).to have_http_status(:ok)
    expect(rule.reload.published).to eq(rule.draft)
    expect(rule).to be_active

    post :pause, params: { inbox_id: inbox.id, id: rule.id, lock_version: rule.lock_version }, as: :json
    expect(response).to have_http_status(:ok)
    expect(rule.reload).not_to be_active
  end

  it 'rejects a destination belonging to another WhatsApp inbox' do
    post :create_rule, params: { inbox_id: other_inbox.id, name: 'Isolated', draft: draft }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    expect(WhatsappTrackingRule.count).to eq(0)
  end

  it 'rejects users without the administrator role' do
    allow(user).to receive(:administrator?).and_return(false)
    get :history, params: { inbox_id: inbox.id }, as: :json
    expect(response).to have_http_status(:forbidden)
  end

  it 'offers only the inbox the module can serve and rejects the others' do
    inbox
    unsupported_inbox

    get :inboxes, as: :json
    expect(response.parsed_body['data']).to eq([{ 'id' => inbox.id, 'name' => inbox.name, 'instance_name' => 'Tracking' }])

    get :rules, params: { inbox_id: unsupported_inbox.id }, as: :json
    expect(response).to have_http_status(:not_found)
  end

  it 'keeps listing the supported inbox when another WhatsApp inbox has lost its channel' do
    inbox
    Channel::Whatsapp.where(id: unsupported_inbox.channel_id).delete_all

    get :inboxes, as: :json

    expect(response.parsed_body['data'].pluck('id')).to eq([inbox.id])
  end

  it 'does not report a match for a draft that has no destination yet' do
    rule = WhatsappTrackingRule.create!(inbox: inbox, name: 'Incompleta', draft: { 'trigger' => 'message_received' })

    post :simulate, params: { inbox_id: inbox.id, id: rule.id, event: { text: 'Olá' } }, as: :json

    expect(response.parsed_body.dig('data', 'result')).to eq('incomplete_draft')
  end

  it 'says in plain words why a rule cannot be published' do
    post :create_rule, params: { inbox_id: inbox.id, name: 'Incompleta', draft: draft.except(:event_name) }, as: :json
    rule = WhatsappTrackingRule.sole
    post :publish, params: { inbox_id: inbox.id, id: rule.id, lock_version: rule.lock_version }, as: :json
    expect(response.parsed_body.dig('error', 'details')).to eq(['Preencha: Evento Meta'])

    rule.update!(draft: draft.merge(filters: { origin: 'ctwa' }).deep_stringify_keys)
    post :publish, params: { inbox_id: inbox.id, id: rule.id, lock_version: rule.reload.lock_version }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body.dig('error', 'details')).to include('A origem Click to WhatsApp só envia para o dataset de mensagens.')
    expect(rule.reload).not_to be_active

    get :rules, params: { inbox_id: inbox.id }, as: :json
    expect(response.parsed_body['data'].sole['publish_problems']).to include('A origem Click to WhatsApp só envia para o dataset de mensagens.')

    post :create_rule, params: { inbox_id: inbox.id, name: '', draft: draft }, as: :json
    expect(response.parsed_body.dig('error', 'details')).to eq(['Informe o nome da regra.'])
  end

  it 'simulates the example event against the rule, including destinations it could never reach' do
    rule = WhatsappTrackingRule.create!(inbox: inbox, name: 'Site', draft: draft.merge(filters: { origin: 'website' }).deep_stringify_keys)

    post :simulate, params: { inbox_id: inbox.id, id: rule.id, event: { text: 'Olá', origin: 'ctwa' } }, as: :json
    expect(response.parsed_body.dig('data', 'result')).to eq('filter_mismatch')

    rule.update!(draft: draft.deep_stringify_keys)
    post :simulate, params: { inbox_id: inbox.id, id: rule.id, event: { text: 'Olá', origin: 'ctwa' } }, as: :json
    expect(response.parsed_body.dig('data', 'result')).to eq('destination_mismatch')
  end

  it 'reports what each destination accepts and what each delivery came from' do
    allow(WhatsappTracking::DeliveryMode).to receive(:capture_inbox_ids).and_return([inbox.id])
    occurred_at = Time.current.change(usec: 0)
    WhatsappTrackingDelivery.observe!(
      inbox_id: inbox.id, dataset_id: destination.dataset_id, credential_ref: destination.credential_ref, event_name: 'Lead',
      event_id: 'e' * 64, occurred_at: occurred_at, attribution: { action_source: 'chat', ads_consent: true, phone: '+5511999999999' },
      context: { rule_name: 'CRA · Lead chat', rule_trigger: 'message_received' }
    )

    get :destinations, params: { inbox_id: inbox.id }, as: :json
    expect(response.parsed_body['data'].sole['channel']).to eq('website')

    get :history, params: { inbox_id: inbox.id }, as: :json
    expect(response.parsed_body['data'].sole).to include('event_id' => 'e' * 64, 'origin' => 'chat', 'rule_name' => 'CRA · Lead chat',
                                                         'trigger' => 'message_received', 'stage_name' => nil,
                                                         'event_time' => occurred_at.utc.iso8601)
  end

  it 'says whether each delivery still accepts a manual retry' do
    states = { 'configuration_error' => 1.hour.ago, 'exhausted' => 8.days.ago, 'observed' => 1.hour.ago }
    states.each_with_index do |(status, occurred_at), index|
      WhatsappTrackingDelivery.enqueue!(
        inbox_id: inbox.id, dataset_id: '123', credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN', event_name: 'Lead',
        event_id: index.to_s.rjust(64, '0'), occurred_at: occurred_at,
        attribution: { action_source: 'chat', ads_consent: true, phone: '+5511999999999' }
      ).update!(status: status)
    end

    get :history, params: { inbox_id: inbox.id }, as: :json

    retryable = response.parsed_body['data'].to_h { |row| [row['status'], row['retryable']] }
    expect(retryable).to eq('configuration_error' => true, 'exhausted' => false, 'observed' => false)
  end

  def whatsapp_inbox(phone, instance: LeadAutomations::CraAcquisition::INSTANCE_ID)
    channel = Channel::Whatsapp.create!(provider: 'evolution', phone_number: phone,
                                        provider_config: { instance_name: 'Tracking', attached_instance_id: instance })
    Inbox.create!(name: phone, channel: channel)
  end
end
