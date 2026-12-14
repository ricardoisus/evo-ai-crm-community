# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Automations settings API', type: :request do
  let(:user) { User.create!(name: 'Admin', email: "auto-#{SecureRandom.hex(4)}@example.com") }
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001',
                              provider_config: { 'instance_name' => 'Synthetic', 'existing_instance_attached' => true,
                                                 'attachment_state' => 'active', 'attached_instance_id' => 'x' })
  end
  let(:inbox) { Inbox.create!(name: 'Synthetic WA', channel: channel, enable_auto_assignment: false) }
  let(:admin) { true }
  let(:valid_params) do
    { name: 'Triagem', client: 'cra', inbox_id: inbox.id, trigger: { kind: 'ad' }, priority: 100,
      typebot_public_id: 'pub-1', actions: { qualificado: [{ type: 'add_labels', labels: ['q'] }], humano: [{ type: 'handoff_human' }] } }
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    current = user
    is_admin = admin
    allow_any_instance_of(Api::BaseController).to receive(:authenticate_request!) do
      Current.user = current
      Current.service_authenticated = true
      Current.authentication_method = 'service_token'
    end
    allow(user).to receive(:administrator?).and_return(is_admin)
  end

  after { Current.reset }

  def make(attrs = {})
    Automation.create!({ name: 'A', inbox: inbox, trigger: { 'kind' => 'ad' }, typebot_public_id: 'pub-1',
                         actions: { 'qualificado' => [{ 'type' => 'add_labels', 'labels' => ['q'] }] } }.merge(attrs))
  end

  def data = JSON.parse(response.body)['data']

  it 'creates_a_draft' do
    post '/api/v1/automations', params: valid_params, as: :json
    expect(response).to have_http_status(:created)
    expect(data).to include('status' => 'draft', 'name' => 'Triagem', 'locked_fields' => [])
    expect(Automation.sole.actions['qualificado'].first['labels']).to eq(['q'])
  end

  it 'rejects_an_inbox_that_is_not_whatsapp_or_instagram' do
    other = Inbox.new(name: 'Web', channel_type: 'Channel::WebWidget', channel_id: SecureRandom.uuid).tap { _1.save!(validate: false) }
    post '/api/v1/automations', params: valid_params.merge(inbox_id: other.id), as: :json
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it 'activate_requires_a_typebot_flow' do
    automation = make(typebot_public_id: nil)
    post "/api/v1/automations/#{automation.id}/activate", as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    expect(automation.reload.status).to eq('draft')
  end

  it 'activate_sets_status_and_activated_at' do
    automation = make
    post "/api/v1/automations/#{automation.id}/activate", as: :json
    expect(response).to have_http_status(:ok)
    expect(automation.reload).to have_attributes(status: 'active')
    expect(automation.activated_at).to be_present
  end

  it 'active_automation_locks_behavior_fields_but_allows_name' do
    automation = make.tap(&:activate!)
    patch "/api/v1/automations/#{automation.id}", params: { typebot_public_id: 'other', lock_version: automation.lock_version }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    patch "/api/v1/automations/#{automation.id}", params: { name: 'Novo nome', lock_version: automation.lock_version }, as: :json
    expect(response).to have_http_status(:ok)
    expect(automation.reload.name).to eq('Novo nome')
  end

  it 'duplicate_creates_a_draft_copy' do
    automation = make.tap(&:activate!)
    post "/api/v1/automations/#{automation.id}/duplicate", as: :json
    expect(response).to have_http_status(:created)
    expect(data).to include('status' => 'draft', 'name' => 'A (cópia)', 'typebot_public_id' => 'pub-1')
    expect(Automation.count).to eq(2)
  end

  it 'pause_closes_open_sessions' do
    automation = make.tap(&:activate!)
    contact = Contact.create!(name: 'Synthetic', phone_number: '+5511999990001')
    ci = ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5511999990001')
    conversation = Conversation.create!(inbox: inbox, contact: contact, contact_inbox: ci)
    session = AutomationSession.create!(conversation: conversation, automation: automation, state: 'waiting',
                                        token: SecureRandom.hex(12), expires_at: 1.day.from_now)
    post "/api/v1/automations/#{automation.id}/pause", as: :json
    expect(response).to have_http_status(:ok)
    expect(session.reload.state).to eq('human')
  end

  context 'with the CRA inbox' do
    let(:channel) do
      Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001',
                                provider_config: { 'instance_name' => 'CRA', 'existing_instance_attached' => true,
                                                   'attachment_state' => 'active',
                                                   'attached_instance_id' => LeadAutomations::CraAcquisition::INSTANCE_ID,
                                                   'cra_qualification_since' => 1.hour.ago.iso8601 })
    end

    it 'activate_with_replace_pauses_entries_in_the_same_transaction' do
      automation = make
      post "/api/v1/automations/#{automation.id}/activate", params: { replace_cra_triage: true }, as: :json
      expect(response).to have_http_status(:ok)
      expect(channel.reload.provider_config['cra_qualification_entries_paused_at']).to be_present
      expect(data['cra_triage']).to include('entries_paused' => true)
    end

    it 'a_failed_activation_leaves_entries_open' do
      automation = make(typebot_public_id: nil)
      post "/api/v1/automations/#{automation.id}/activate", params: { replace_cra_triage: true }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(channel.reload.provider_config).not_to have_key('cra_qualification_entries_paused_at')
    end

    it 'activate_without_replace_keeps_the_triage_running' do
      automation = make
      post "/api/v1/automations/#{automation.id}/activate", as: :json
      expect(channel.reload.provider_config).not_to have_key('cra_qualification_entries_paused_at')
    end

    it 'pause_and_test_leave_the_pause_alone_unless_resume_is_asked' do
      automation = make
      post "/api/v1/automations/#{automation.id}/activate", params: { replace_cra_triage: true }, as: :json
      post "/api/v1/automations/#{automation.id}/pause", as: :json
      expect(channel.reload.provider_config['cra_qualification_entries_paused_at']).to be_present
      post "/api/v1/automations/#{automation.id}/start_test", as: :json
      expect(channel.reload.provider_config['cra_qualification_entries_paused_at']).to be_present
    end

    it 'the_texts_screen_reports_when_entries_are_paused' do
      inbox
      get "/api/v1/cra_qualification/#{inbox.id}", as: :json
      expect(data['entries_paused']).to be(false)
      CraQualification::Flow.pause_entries!(channel)
      get "/api/v1/cra_qualification/#{inbox.id}", as: :json
      expect(data['entries_paused']).to be(true)
    end

    it 'resume_removes_the_pause' do
      automation = make
      post "/api/v1/automations/#{automation.id}/activate", params: { replace_cra_triage: true }, as: :json
      post "/api/v1/automations/#{automation.id}/pause", params: { resume_cra_triage: true }, as: :json
      expect(response).to have_http_status(:ok)
      expect(channel.reload.provider_config).not_to have_key('cra_qualification_entries_paused_at')
      expect(data['cra_triage']).to include('entries_paused' => false)
    end
  end

  it 'replace_is_refused_outside_the_cra_inbox' do
    automation = make
    post "/api/v1/automations/#{automation.id}/activate", params: { replace_cra_triage: true }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    expect(automation.reload.status).to eq('draft')
  end

  it 'stale_lock_version_returns_409' do
    automation = make
    patch "/api/v1/automations/#{automation.id}", params: { name: 'x', lock_version: 99 }, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'only_drafts_can_be_deleted' do
    automation = make.tap(&:activate!)
    delete "/api/v1/automations/#{automation.id}", as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    draft = make
    delete "/api/v1/automations/#{draft.id}", as: :json
    expect(response).to have_http_status(:ok)
  end

  it 'index_flags_overlap_and_counts_sessions' do
    first = make.tap(&:activate!)
    second = make(name: 'B').tap(&:activate!)
    get '/api/v1/automations', as: :json
    rows = data['automations'].index_by { _1['id'] }
    expect(rows[first.id]['overlap']).to eq([second.id])
    expect(rows[first.id]['stats']).to eq('open' => 0, 'done' => 0, 'human' => 0, 'stuck' => 0)
    expect(data['existing']).to eq([])
  end

  it 'sessions_do_not_expose_answers_or_contact_data' do
    automation = make.tap(&:activate!)
    contact = Contact.create!(name: 'Synthetic', phone_number: '+5511999990001')
    ci = ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5511999990001')
    conversation = Conversation.create!(inbox: inbox, contact: contact, contact_inbox: ci)
    AutomationSession.create!(conversation: conversation, automation: automation, state: 'done', result: 'qualificado',
                              token: SecureRandom.hex(12), expires_at: 1.day.from_now,
                              answers: [{ 'question' => 'Saúde?', 'answer' => 'segredo' }])
    get "/api/v1/automations/#{automation.id}/sessions", as: :json
    expect(response.body).not_to include('segredo')
    expect(response.body).not_to include('5511999990001')
    expect(data.first).to include('state' => 'done', 'result' => 'qualificado', 'answers_count' => 1)
  end

  it 'inboxes_lists_whatsapp_with_limits' do
    inbox
    get '/api/v1/automations/inboxes', as: :json
    expect(data.first).to include('id' => inbox.id, 'channel_type' => 'Channel::Whatsapp')
    expect(data.first['limits']).to include('choice_max' => 10)
  end

  context 'when the user is not an administrator' do
    let(:admin) { false }

    it 'non_admin_is_forbidden' do
      get '/api/v1/automations', as: :json
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'ai takeover' do
    let(:settings) do
      { reminders: [{ after_seconds: 120, text: 'Oi! {pergunta}' }],
        ai_takeover: { closing_text: 'Obrigado', instructions: '', quiet_start: '22', quiet_end: 7, since: '2020-01-01T00:00:00Z' } }
    end

    it 'is saved and returned, with since set by the server' do
      post '/api/v1/automations', params: valid_params.merge(settings: settings), as: :json
      expect(response).to have_http_status(:created)
      saved = data.dig('settings', 'ai_takeover')
      expect(saved).to include('closing_text' => 'Obrigado', 'quiet_start' => 22, 'quiet_end' => 7)
      expect(saved).not_to have_key('instructions')
      expect(Time.iso8601(saved['since'])).to be_within(1.minute).of(Time.current)
    end

    it 'keeps since on edit and gives the copy its own' do
      automation = travel_to(3.days.ago) do
        make(settings: { 'reminders' => [{ 'after_seconds' => 120, 'text' => 'Oi' }], 'ai_takeover' => { 'closing_text' => 'x' } })
      end
      since = automation.ai_takeover['since']
      patch "/api/v1/automations/#{automation.id}", params: { settings: settings, lock_version: automation.lock_version }, as: :json
      expect(data.dig('settings', 'ai_takeover', 'since')).to eq(since)
      post "/api/v1/automations/#{automation.id}/duplicate", as: :json
      expect(data.dig('settings', 'ai_takeover', 'since')).not_to eq(since)
    end

    it 'is refused without a closing text' do
      post '/api/v1/automations', params: valid_params.merge(settings: settings.merge(ai_takeover: { closing_text: '' })), as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end
