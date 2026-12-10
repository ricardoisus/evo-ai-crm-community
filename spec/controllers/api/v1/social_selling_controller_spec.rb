# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Api::V1::SocialSellingController, type: :controller do
  let(:user) { User.create!(email: "ss-#{SecureRandom.hex(3)}@example.com", name: 'Ricardo') }
  let(:channel) do
    Channel::Instagram.new(instagram_id: "ig#{SecureRandom.hex(4)}", access_token: 't', expires_at: 30.days.from_now).tap do |c|
      c.save!(validate: false)
    end
  end
  let(:inbox) { Inbox.create!(name: 'inconvendas', channel: channel, enable_auto_assignment: false) }

  before do
    allow_any_instance_of(Channel::Instagram).to receive(:subscribe).and_return(true)
    allow(user).to receive(:administrator?).and_return(true)
    allow(controller).to receive(:authenticate_request!) do
      Current.user = user
      Current.service_authenticated = true
    end
  end

  after { Current.reset }

  it 'lista caixas do Instagram e devolve visão geral com saúde e números' do
    inbox
    get :inboxes, as: :json
    expect(response.parsed_body['data'].map { |b| b['name'] }).to include('inconvendas')

    get :show, params: { inbox_id: inbox.id }, as: :json
    data = response.parsed_body['data']
    expect(data['settings']).to include('enabled' => false, 'hours_start' => 8, 'hours_end' => 21, 'max_followups' => 3)
    expect(data['health']).to include('graph_token' => false, 'agent' => nil, 'agent_key' => false)
    expect(data['stats']['by_status']).to include('pendente_triagem' => 0)
  end

  it 'liga, salva configuração, pausa e retoma' do
    patch :update, params: { inbox_id: inbox.id, settings: { enabled: true, hours_start: 9, opening_interval_min: [4, 9],
                                                             followup_messages: { '2' => "Novo texto.\n\nFaz sentido?" } } }, as: :json
    expect(response).to have_http_status(:ok)
    s = SocialSellingSetting.find_by(inbox_id: inbox.id)
    expect(s).to be_enabled
    expect(s[:hours_start]).to eq(9)
    expect(s[:opening_interval_min]).to eq([4.0, 9.0])
    expect(s[:followup_messages]['2']).to start_with('Novo texto.')
    expect(s[:followup_messages]['1']).to start_with('Retomando')
    expect(s[:sender_user_id]).to eq(user.id)

    patch :update, params: { inbox_id: inbox.id, settings: { hours_start: 22, hours_end: 8 } }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)

    post :pause, params: { inbox_id: inbox.id, reason: 'teste' }, as: :json
    expect(s.reload.paused_reason).to eq('teste')
    post :resume, params: { inbox_id: inbox.id }, as: :json
    expect(s.reload.paused_reason).to be_nil
  end

  it 'adiciona perfis em lote, ignora duplicados e permite editar, pular, marcar enviado e remover' do
    post :create_prospects, params: { inbox_id: inbox.id, usernames: "@ana.joias\nhttps://instagram.com/Bia_Semijoias/ ana.joias !!", origin: 'lista',
                                      profile_notes: 'Marca de semijoias' }, as: :json
    expect(response).to have_http_status(:created)
    body = response.parsed_body['data']
    expect(body['created'].map { |p| p['username'] }).to eq(%w[ana.joias bia_semijoias])
    expect(body['skipped'].map { |s| s['username'] }).to eq(['!!'])

    post :create_prospects, params: { inbox_id: inbox.id, usernames: 'ana.joias' }, as: :json
    expect(response.parsed_body.dig('data', 'skipped', 0, 'username')).to eq('ana.joias')

    p = SocialSellingProspect.find_by(username: 'ana.joias')
    patch :update_prospect, params: { inbox_id: inbox.id, id: p.id, opening_message: "Oi, Ana!\n\nHoje você trabalha com revendedoras?" }, as: :json
    expect(response).to have_http_status(:ok)
    patch :update_prospect,
          params: { inbox_id: inbox.id, id: p.id, opening_message: "Oi!\n\nQue tal uma reunião amanhã?\n\nHoje você trabalha com revendedoras?" }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)

    get :prospects, params: { inbox_id: inbox.id, status: 'pendente_triagem', q: 'ana' }, as: :json
    expect(response.parsed_body['meta']['total']).to eq(1)

    post :mark_sent, params: { inbox_id: inbox.id, id: p.id }, as: :json
    expect(p.reload.status).to eq('abordado')
    post :mark_sent, params: { inbox_id: inbox.id, id: p.id }, as: :json
    expect(response).to have_http_status(:conflict)

    other = SocialSellingProspect.find_by(username: 'bia_semijoias')
    post :skip, params: { inbox_id: inbox.id, id: other.id, reason: 'não é o público' }, as: :json
    expect(other.reload.status).to eq('pulado')

    get :prospect, params: { inbox_id: inbox.id, id: p.id }, as: :json
    expect(response.parsed_body.dig('data', 'events').first['type']).to eq('abertura')

    delete :destroy_prospect, params: { inbox_id: inbox.id, id: other.id }, as: :json
    expect(SocialSellingProspect.where(id: other.id)).to be_empty
  end

  it 'ao adicionar, liga o perfil ao contato que já escreveu e mostra a janela de 24 h' do
    contact = Contact.create!(name: 'Ricardo Henrique', additional_attributes: { 'social_instagram_user_name' => 'oricardohenrique_' })
    ci = ContactInbox.create!(inbox: inbox, contact: contact, source_id: 'igsid1')
    conv = Conversation.create!(inbox: inbox, contact: contact, contact_inbox: ci, status: :open)
    allow(ActionCableListener.instance).to receive(:message_created)
    conv.messages.create!(inbox: inbox, message_type: :incoming, content: 'Olá', sender: contact, created_at: 2.hours.ago)
    post :create_prospects, params: { inbox_id: inbox.id, usernames: '@oricardohenrique_', origin: 'teste', profile_notes: 'Engenheiro' }, as: :json
    created = response.parsed_body.dig('data', 'created', 0)
    expect(created).to include('display_name' => 'Ricardo Henrique', 'window_open' => true, 'conversation_id' => conv.id, 'origin' => 'teste')
  end

  it 'não aceita caixa que não é do Instagram' do
    api_box = Inbox.create!(name: 'api', channel: Channel::Api.create!, enable_auto_assignment: false)
    get :show, params: { inbox_id: api_box.id }, as: :json
    expect(response).to have_http_status(:not_found)
  end
end
