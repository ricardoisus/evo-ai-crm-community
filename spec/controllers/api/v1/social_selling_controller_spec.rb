# frozen_string_literal: true

require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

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
    allow(SocialSelling::DirectSync).to receive(:fresh?).and_return(true)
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

  describe 'seguidores e navegador do homelab (fase 2)' do
    include ActiveJob::TestHelper

    let(:gw) { 'https://ig-gateway.test' }

    before do
      ActiveJob::Base.queue_adapter = :test
      allow(SocialSelling::Gateway).to receive(:token).and_return('segredo')
    end

    around { |ex| ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: gw) { ex.run } }

    after { WebMock.reset! }

    it 'salva a configuração nova e mostra a conexão sem expor o token; o endereço do gateway vem só do servidor' do
      patch :update, params: { inbox_id: inbox.id, settings: { gateway_url: 'https://evil.example', follower_sync_enabled: true, follower_sync_minutes: 15,
                                                               follower_full_read_hours: 8, browser_openings_per_day: 25,
                                                               exclude_usernames: "@incon.assessoria, Incon.Oficial" } }, as: :json
      expect(response).to have_http_status(:ok)
      s = SocialSellingSetting.find_by(inbox_id: inbox.id)
      expect(s.cfg).not_to have_key('gateway_url') # a tela não redireciona o token
      expect(s.cfg).to include('follower_sync_enabled' => true, 'follower_sync_minutes' => 15,
                               'follower_full_read_hours' => 8.0, 'browser_openings_per_day' => 25,
                               'exclude_usernames' => %w[incon.assessoria incon.oficial], 'max_openings_per_day' => 30)
      data = response.parsed_body['data']
      expect(data['settings']).to include('browser_openings_per_day' => 25)
      expect(data['settings']).not_to have_key('gateway_url')
      expect(data['connection']['gateway']).to eq('configured' => true, 'url' => gw, 'url_set' => true, 'token_set' => true,
                                                  'remote_login_url' => nil)
      expect(response.body).not_to include('segredo')

      patch :update, params: { inbox_id: inbox.id, settings: { browser_openings_per_day: 500 } }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'consulta a conexão, confirma a sessão e pede leitura de seguidores' do
      SocialSellingSetting.create!(inbox: inbox, config: { 'gateway_url' => gw })
      stub_request(:get, "#{gw}/status").to_return(status: 200, body: { session: 'bloqueada', motivo: 'checkpoint', account: 'incon.vendas' }.to_json)
      get :connection, params: { inbox_id: inbox.id }, as: :json
      browser = response.parsed_body.dig('data', 'browser')
      expect(browser).to include('paused' => true, 'motivo' => 'checkpoint', 'session' => 'bloqueada', 'reachable' => true)
      expect(browser['motivo_text']).to include('confirme que é você')

      stub_request(:post, "#{gw}/session/confirm").to_return(status: 200, body: { session: 'ok', account: 'incon.vendas' }.to_json)
      post :confirm_connection, params: { inbox_id: inbox.id }, as: :json
      expect(response.parsed_body.dig('data', 'browser')).to include('paused' => false, 'session' => 'ok')

      expect { post :sync_followers, params: { inbox_id: inbox.id }, as: :json }
        .to have_enqueued_job(SocialSelling::FollowerSyncJob).with(inbox.id, true)
      expect(response).to have_http_status(:accepted)

      expect { post :sync_direct, params: { inbox_id: inbox.id }, as: :json }
        .to have_enqueued_job(SocialSelling::DirectSyncJob).with(inbox.id)
      expect(response.parsed_body.dig('data', 'direct_sync')).to include('enabled' => true, 'running' => false)
    end

    it 'conversa em andamento: situação própria e "Enviar agora" recusado' do
      SocialSellingSetting.create!(inbox: inbox, config: { 'hours_start' => 0, 'hours_end' => 24 })
      p = SocialSellingProspect.create!(inbox_id: inbox.id, username: 'thais', status: 'conversa_existente')
      get :prospects, params: { inbox_id: inbox.id, situation: 'conversa_existente' }, as: :json
      expect(response.parsed_body['data'].map { |x| x['situation'] }).to eq(['conversa_existente'])
      post :send_now, params: { inbox_id: inbox.id, id: p.id }, as: :json
      expect(response).to have_http_status(:conflict)
    end

    it 'sem gateway configurado (ou endereço http), "ler seguidores agora" responde 409' do
      [nil, 'http://ig-gateway.test'].each do |url|
        ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: url) do
          post :sync_followers, params: { inbox_id: inbox.id }, as: :json
          expect(response).to have_http_status(:conflict)
          get :show, params: { inbox_id: inbox.id }, as: :json
          expect(response.parsed_body.dig('data', 'connection', 'gateway')).to include('configured' => false, 'url' => nil,
                                                                                    'url_set' => url.present?)
        end
      end
    end

    it '"Enviar agora" não envia a conta da lista de exclusão' do
      SocialSellingSetting.create!(inbox: inbox, config: { 'hours_start' => 0, 'hours_end' => 24, 'exclude_usernames' => ['ana'] })
      p = SocialSellingProspect.create!(inbox_id: inbox.id, username: 'ana', status: 'triado',
                                        dossier: { 'decisao' => 'abordar', 'abertura_versao' => SocialSelling::OpeningWriter::VERSION },
                                        opening_message: "Oi!\n\nHoje você trabalha com revendedoras?")
      expect { post :send_now, params: { inbox_id: inbox.id, id: p.id }, as: :json }.not_to have_enqueued_job(SocialSelling::OpenJob)
      expect(response.parsed_body.dig('meta', 'result', 'action')).to eq('excluido')
      expect(p.reload).to have_attributes(status: 'pulado', approached_at: nil)
    end

    it 'filtra por origem e situação, lista perdidos com motivo e data e "abordar mesmo assim" reabre' do
      setting = SocialSellingSetting.create!(inbox: inbox, config: {})
      base = { inbox_id: inbox.id }
      SocialSellingProspect.create!(base.merge(username: 'novo1', origin: 'novo_seguidor'))
      SocialSellingProspect.create!(base.merge(username: 'antigo1', origin: 'seguidor_existente', status: 'triado'))
      lost = SocialSellingProspect.create!(base.merge(username: 'agencia', origin: 'seguidor_existente', status: 'nao_abordar',
                                                      decision: 'nao_abordar', dossier: { 'fonte' => 'navegador' },
                                                      lost_reason: 'Fora do perfil: agência', lost_at: 1.hour.ago))

      get :prospects, params: { inbox_id: inbox.id, origin: 'seguidor_existente', situation: 'fila' }, as: :json
      expect(response.parsed_body['data'].map { |p| p['username'] }).to eq(['antigo1'])
      expect(response.parsed_body['data'].first).to include('situation' => 'fila', 'origin' => 'seguidor_existente')

      get :lost, params: { inbox_id: inbox.id }, as: :json
      item = response.parsed_body['data'].sole
      expect(item).to include('username' => 'agencia', 'lost_reason' => 'Fora do perfil: agência', 'situation' => 'perdidos')
      expect(item['lost_at']).to be_present

      allow_any_instance_of(SocialSelling::OpeningWriter).to receive(:call).and_return("Oi!\n\nHoje você trabalha com revendedoras?")
      post :approve, params: { inbox_id: inbox.id, id: lost.id }, as: :json
      expect(lost.reload).to have_attributes(status: 'triado', lost_at: nil, lost_reason: nil, force_approach: true)

      get :show, params: { inbox_id: inbox.id }, as: :json
      stats = response.parsed_body.dig('data', 'stats')
      expect(stats['by_origin']).to include('seguidor_existente' => 2, 'novo_seguidor' => 1)
      expect(stats['by_situation']).to include('fila' => 3, 'perdidos' => 0)
      expect(setting).to be_present
    end

    it '"Enviar agora" sem janela e com navegador agenda o envio em segundo plano; envio incerto é conferido' do
      SocialSellingSetting.create!(inbox: inbox, config: { 'gateway_url' => gw, 'hours_start' => 0, 'hours_end' => 24 })
      p = SocialSellingProspect.create!(inbox_id: inbox.id, username: 'ana', status: 'triado',
                                        dossier: { 'decisao' => 'abordar', 'abertura_versao' => SocialSelling::OpeningWriter::VERSION },
                                        opening_message: "Oi!\n\nHoje você trabalha com revendedoras?")
      expect { post :send_now, params: { inbox_id: inbox.id, id: p.id }, as: :json }.to have_enqueued_job(SocialSelling::OpenJob).with(p.id)
      expect(response.parsed_body.dig('meta', 'result', 'action')).to eq('abertura_agendada')
      expect(p.reload.approached_at).to be_nil

      p.update!(status: 'abordado', approached_at: Time.current, opening_channel: 'navegador', opening_uncertain: true)
      post :check_opening, params: { inbox_id: inbox.id, id: p.id, sent: false }, as: :json
      expect(p.reload).to have_attributes(status: 'abordagem_manual', approached_at: nil, opening_uncertain: false)
      post :check_opening, params: { inbox_id: inbox.id, id: p.id, sent: true }, as: :json
      expect(response).to have_http_status(:conflict)
    end

    it 'guarda o endereço da tela remota (só https) e mostra na conexão' do
      patch :update, params: { inbox_id: inbox.id, settings: { remote_login_url: ' https://ig-login.exemplo.com/vnc.html ' } }, as: :json
      expect(response).to have_http_status(:ok)
      data = response.parsed_body['data']
      expect(data['settings']['remote_login_url']).to eq('https://ig-login.exemplo.com/vnc.html')
      expect(data.dig('connection', 'gateway', 'remote_login_url')).to eq('https://ig-login.exemplo.com/vnc.html')

      %w[http://ig-login.exemplo.com javascript:alert(1) ig-login.exemplo.com].each do |bad|
        patch :update, params: { inbox_id: inbox.id, settings: { remote_login_url: bad } }, as: :json
        expect(response).to have_http_status(:unprocessable_entity)
      end
      patch :update, params: { inbox_id: inbox.id, settings: { remote_login_url: '' } }, as: :json
      expect(response.parsed_body.dig('data', 'settings', 'remote_login_url')).to be_nil
    end

    it 'não deixa editar a abertura depois de enviada ou durante a conferência do envio' do
      SocialSellingSetting.create!(inbox: inbox, config: { 'gateway_url' => gw })
      text = "Oi!\n\nHoje você trabalha com revendedoras?"
      p = SocialSellingProspect.create!(inbox_id: inbox.id, username: 'ana', status: 'verificando_envio', approached_at: Time.current,
                                        opening_channel: 'navegador', opening_message: text)
      patch :update_prospect, params: { inbox_id: inbox.id, id: p.id, opening_message: "Olá!\n\nHoje você trabalha com revendedoras?" }, as: :json
      expect(response).to have_http_status(:conflict)
      expect(p.reload.opening_message).to eq(text)
      patch :update_prospect, params: { inbox_id: inbox.id, id: p.id, profile_notes: 'marca de semijoias' }, as: :json
      expect(response).to have_http_status(:ok)
    end
  end
end
