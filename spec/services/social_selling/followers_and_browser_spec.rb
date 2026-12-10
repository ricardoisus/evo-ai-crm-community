require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true) # mesmo padrão de spec/requests/internal/vetorial_agent_spec.rb

# Fase 2 do design 2026-12-10-social-selling-seguidores: seguidores, triagem e abertura pelo navegador do homelab
# (instagram-gateway, stubado com WebMock), card de Perdido por contato, pausa por 423 e eco presente/ausente.
RSpec.describe 'Social Selling: seguidores e navegador do homelab' do
  include ActiveJob::TestHelper

  GW = 'https://ig-gateway.test'.freeze
  GRAPH = 'https://graph.facebook.com/v21.0'.freeze

  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:user) { User.create!(name: 'Ricardo', email: "r#{SecureRandom.hex(3)}@ex.com") }
  let(:creator) { User.create!(name: 'Dev', email: "d#{SecureRandom.hex(3)}@ex.com") }
  let(:pipeline) { Pipeline.create!(name: "Social Selling #{SecureRandom.hex(2)}", pipeline_type: 'sales', created_by: creator) }
  let(:stages) do
    %w[novo qualificacao ganho perdido].each_with_index.to_h do |key, i|
      [key, PipelineStage.create!(pipeline: pipeline, name: key.capitalize, position: i + 1)]
    end
  end
  let(:config) do
    { 'sender_user_id' => user.id, 'opening_interval_min' => [3, 8], 'gateway_url' => GW, 'ig_business_id' => '17841',
      'follower_sync_enabled' => true, 'notify_user_ids' => [user.id],
      'pipeline_id' => pipeline.id, 'stage_ids' => stages.transform_values(&:id) }
  end
  let(:setting) { SocialSellingSetting.create!(inbox: box, enabled: true, config: config) }
  let(:cycle) { SocialSelling::Cycle.new(setting.reload) }
  let(:noon) { Time.zone.parse('2026-12-10 15:00:00 UTC') } # 12:00 em Brasília
  let(:dossier) do
    { 'fonte' => 'navegador', 'classe' => 'inconclusivo', 'decisao' => 'abordar', 'motivo_decisao' => 'Engenheira, perfil cuidado',
      'gancho' => '', 'sinais' => [], 'genero' => 'feminino' }
  end
  let(:opening) { "Oi, Ana!\n\nVi que você chegou por aqui, seja muito bem-vinda!\n\nHoje você trabalha com revendedoras?" }

  def json(body, status = 200)
    { status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  def prospect(attrs = {})
    SocialSellingProspect.create!({ inbox: box, username: 'ana.semijoias', origin: 'novo_seguidor', display_name: 'Ana' }.merge(attrs))
  end

  def queued(attrs = {})
    prospect({ status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening }.merge(attrs))
  end

  def ig_contact(username, name: 'Ana')
    contact = Contact.create!(name: name, additional_attributes: { 'social_instagram_user_name' => username })
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    [contact, ci]
  end

  def stub_send(status: 'enviado', http: 200, **extra)
    stub_request(:post, "#{GW}/messages").to_return(json({ status: status }.merge(extra), http))
  end

  before do
    Current.reset # outro spec pode deixar Current.user de um registro já desfeito (FK em deal_history_events)
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
    allow(SocialSelling::Gateway).to receive(:token).and_return('segredo-do-gateway')
    allow(SocialSelling::ProfileFetcher).to receive(:token).and_return('graph-token')
    allow_any_instance_of(SocialSelling::OpeningWriter).to receive(:call).and_return(opening)
    allow_any_instance_of(SocialSelling::FollowupWriter).to receive(:call)
      .and_return("Retomando por aqui, Ricardo.\n\nHoje você trabalha com revendedoras?")
    # conversas do Direct já lidas (sem ninguém nelas): ver spec/services/social_selling/existing_conversation_spec.rb
    allow(SocialSelling::DirectSync).to receive(:fresh?).and_return(true)
    allow_any_instance_of(SocialSelling::DirectSync).to receive(:call)
    travel_to noon
  end

  around { |ex| ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: GW) { ex.run } }

  after { WebMock.reset! }

  describe SocialSelling::Gateway do
    let(:gateway) { described_class.new(setting) }

    it 'manda o Bearer, devolve o JSON e traduz os erros do contrato' do
      stub_request(:get, "#{GW}/status").with(headers: { 'Authorization' => 'Bearer segredo-do-gateway' })
                                       .to_return(json({ session: 'ok', account: 'incon.vendas', busy: false }))
      expect(gateway.status['session']).to eq('ok')

      stub_request(:get, "#{GW}/profiles/ana.semijoias").to_return(json({ erro: 'sessao_bloqueada', motivo: 'checkpoint' }, 423))
      expect { gateway.profile('ana.semijoias') }.to raise_error(SocialSelling::Gateway::Blocked) { |e| expect(e.motivo).to eq('checkpoint') }

      stub_request(:get, "#{GW}/followers").to_return(json({ erro: 'ocupado' }, 409))
      expect { gateway.followers }.to raise_error(SocialSelling::Gateway::Busy)

      stub_request(:get, "#{GW}/profiles/ninguem").to_return(json({ erro: 'perfil_nao_encontrado' }, 404))
      expect { gateway.profile('ninguem') }.to raise_error(SocialSelling::Gateway::NotFound)

      stub_request(:get, "#{GW}/status").to_raise(Errno::ECONNREFUSED)
      expect { gateway.status }.to raise_error(SocialSelling::Gateway::Unavailable)

      stub_request(:post, "#{GW}/messages").to_timeout
      expect { gateway.send_message(username: 'a', text: 'b', idempotency_key: 'k') }.to raise_error(SocialSelling::Gateway::Error)
      stub_request(:post, "#{GW}/messages").to_raise(Net::ReadTimeout)
      expect { gateway.send_message(username: 'a', text: 'b', idempotency_key: 'k') }.to raise_error(SocialSelling::Gateway::Uncertain)
      stub_request(:post, "#{GW}/messages").to_return(status: 530, body: 'origin down')
      expect { gateway.send_message(username: 'a', text: 'b', idempotency_key: 'k') }.to raise_error(SocialSelling::Gateway::Unavailable)
    end

    it 'não fica configurado sem token ou sem endereço, e o token nunca vai para o log' do
      allow(SocialSelling::Gateway).to receive(:token).and_return(nil)
      expect(described_class.configured?(setting)).to be(false)
      allow(SocialSelling::Gateway).to receive(:token).and_return('segredo-do-gateway')
      io = StringIO.new
      allow(Rails).to receive(:logger).and_return(Logger.new(io))
      stub_request(:get, "#{GW}/followers").to_return(json({ erro: 'nao_autorizado' }, 401))
      expect { gateway.followers }.to raise_error(SocialSelling::Gateway::Error, 'nao_autorizado')
      expect(io.string).not_to include('segredo-do-gateway')
    end

    # Produção, 10/12/2026: a conexão do Postgres parada durante o GET /followers (~1 min) caía e a gravação seguinte
    # falhava com ConnectionFailed. Fora de transação a conexão volta ao pool antes da espera; dentro, nunca.
    context 'com a conexão do banco durante a espera pelo gateway' do
      let(:pool) { ActiveRecord::Base.connection_pool }

      before do
        setting # cria antes de observar o pool
        stub_request(:get, "#{GW}/followers").to_return(json({ count: 0, complete: true, followers: [] }))
      end

      it 'fora de transação devolve a conexão ao pool antes do pedido' do
        allow(pool.connection).to receive(:transaction_open?).and_return(false)
        expect(pool).to receive(:release_connection).once.ordered
        expect(Net::HTTP).to receive(:start).once.ordered.and_call_original
        expect(gateway.followers['complete']).to be(true)
      end

      it 'dentro de transação mantém a conexão' do
        allow(pool.connection).to receive(:transaction_open?).and_return(true)
        expect(pool).not_to receive(:release_connection)
        expect(gateway.followers['complete']).to be(true)
      end
    end
  end

  describe SocialSelling::FollowerSync do
    let(:sync) { SocialSelling::FollowerSync.new(setting.reload) }
    let(:followers) do
      [{ username: 'Ana.Semijoias', full_name: 'Ana', is_private: false }, { username: 'bia', full_name: 'Bia', is_private: true },
       { username: 'incon.assessoria', full_name: 'Incon', is_private: false }]
    end

    def stub_count(count)
      stub_request(:get, %r{#{GRAPH}/17841\?.*fields=followers_count}).to_return(json({ followers_count: count, id: '17841' }))
    end

    it 'primeira execução importa todos como seguidor_existente, sem as contas excluídas' do
      setting.update!(config: setting.config.merge('exclude_usernames' => ['@incon.assessoria']))
      stub_count(3)
      stub_request(:get, "#{GW}/followers").to_return(json({ count: 3, complete: true, followers: followers, read_at: noon.iso8601 }))
      st = sync.call
      expect(st).to include('last_result' => 'importacao_inicial', 'last_imported' => 2, 'known_count' => 3, 'last_count' => 3)
      list = SocialSellingProspect.where(inbox: box).order(:username)
      expect(list.map(&:username)).to eq(%w[ana.semijoias bia])
      expect(list.map(&:origin).uniq).to eq(['seguidor_existente'])
      expect(list.last.is_private).to be(true)
      expect(list.first.status).to eq('pendente_triagem')
      expect(list.first.events.last['type']).to eq('seguidor_existente')
    end

    it 'depois só lê de novo quando a contagem muda, com a fila vazia; novos entram como novo_seguidor' do
      stub_count(3)
      stub_request(:get, "#{GW}/followers").to_return(json({ count: 3, complete: true, followers: followers.first(2), read_at: noon.iso8601 }))
      sync.call
      SocialSellingProspect.update_all(status: 'abordado', approached_at: noon) # fila vazia

      travel_to noon + 11.minutes
      expect(SocialSelling::FollowerSync.new(setting.reload).call['last_result']).to eq('sem_mudanca')
      expect(a_request(:get, "#{GW}/followers")).to have_been_made.once

      travel_to noon + 22.minutes
      stub_count(4)
      stub_request(:get, "#{GW}/followers")
        .to_return(json({ count: 4, complete: true, followers: followers.first(2) + [{ username: 'carla.joias', full_name: 'Carla' }], read_at: noon.iso8601 }))
      st = SocialSelling::FollowerSync.new(setting.reload).call
      expect(st['last_result']).to eq('lido')
      carla = SocialSellingProspect.find_by(username: 'carla.joias')
      expect(carla.origin).to eq('novo_seguidor')
      expect(carla.followed_at).to be_present
      expect(carla.events.last).to include('type' => 'seguiu')
    end

    it 'fila primeiro: com gente na fila não pede a lista, mas continua contando; o botão força' do
      stub_count(3)
      stub_request(:get, "#{GW}/followers").to_return(json({ count: 3, complete: true, followers: followers.first(2), read_at: noon.iso8601 }))
      sync.call # importação: 2 pendentes de triagem = fila cheia
      travel_to noon + 11.minutes
      stub_count(5)
      st = SocialSelling::FollowerSync.new(setting.reload).call
      expect(st).to include('last_result' => 'aguardando_fila', 'queue_size' => 2, 'pending_new' => 2, 'last_count' => 5)
      expect(a_request(:get, "#{GW}/followers")).to have_been_made.once

      expect(SocialSelling::FollowerSync.new(setting.reload).call(force: true)['last_result']).to eq('lido')
      expect(a_request(:get, "#{GW}/followers")).to have_been_made.twice
    end

    it 'homelab fora é estado normal: registra e não pausa nada' do
      stub_count(3)
      stub_request(:get, "#{GW}/followers").to_raise(Errno::ECONNREFUSED)
      st = sync.call
      expect(st).to include('last_result' => 'homelab_indisponivel')
      expect(st['last_error']).to start_with('homelab_indisponivel')
      expect(setting.reload.paused_reason).to be_nil
      expect(setting.browser_paused?).to be(false)
    end

    it '423 na leitura pausa o navegador e avisa uma vez' do
      stub_count(3)
      stub_request(:get, "#{GW}/followers").to_return(json({ erro: 'sessao_bloqueada', session: 'bloqueada', motivo: 'checkpoint' }, 423))
      expect do
        expect(sync.call['last_result']).to eq('navegador_bloqueado')
      end.to have_enqueued_mail(AdministratorNotifications::ChannelNotificationsMailer, :social_selling_browser_blocked)
      expect(setting.reload.browser_paused?).to be(true)
      expect(setting.paused_reason).to be_nil # o resto do Social Selling segue
    end

    it 'o job roda só no intervalo de cada caixa e respeita o desligamento da detecção' do
      setting
      stub_count(3)
      stub_request(:get, "#{GW}/followers").to_return(json({ count: 3, complete: true, followers: followers.first(2), read_at: noon.iso8601 }))
      SocialSelling::FollowerSyncJob.perform_now
      SocialSelling::FollowerSyncJob.perform_now
      expect(a_request(:get, %r{#{GRAPH}/17841\?})).to have_been_made.once
      setting.update!(config: setting.config.merge('follower_sync_enabled' => false))
      travel_to noon + 30.minutes
      SocialSelling::FollowerSyncJob.perform_now
      expect(a_request(:get, %r{#{GRAPH}/17841\?})).to have_been_made.once
    end
  end

  describe 'triagem com o perfil do navegador' do
    let(:llm) { instance_double(SocialSelling::Llm, last_usage: nil) }

    before do
      allow(SocialSelling::Llm).to receive(:new).and_return(llm)
      stub_request(:get, %r{#{GRAPH}/17841\?.*fields=business_discovery}).to_return(json({ error: { message: 'not business' } }, 400))
    end

    it 'business_discovery recusou -> lê pelo navegador (data: URL usada como vem, no mosaico) e registra o evento' do
      pic = "data:image/png;base64,#{Base64.strict_encode64(Vips::Image.black(64, 64).add(120).cast(:uchar).pngsave_buffer)}"
      stub_request(:get, "#{GW}/profiles/ana.semijoias")
        .to_return(json({ username: 'ana.semijoias', name: 'Ana', biography: 'Engenheira', is_private: true,
                          profile_picture_url: pic, media: { data: [] }, read_at: noon.iso8601 }))
      expect(llm).to receive(:chat) do |messages, **|
        content = messages.last[:content]
        expect(content.first[:text]).to include('perfil fechado (privado)')
        expect(content.size).to eq(2)
        expect(content.last[:image_url][:url]).to start_with('data:image/jpeg;base64,')
        expect(content.first[:text]).to include('mosaico com 1 quadro(s)', 'quadro 1 = foto de perfil')
        { 'classe' => 'inconclusivo', 'decisao' => 'abordar', 'motivo_decisao' => 'Engenheira' }
      end
      p = prospect
      expect(cycle.triage!(p)).to be(true)
      expect(p.reload.dossier).to include('fonte' => 'navegador', 'privado' => true)
      expect(p.events.map { |e| e['type'] }).to include('perfil_navegador', 'triagem')
    end

    it 'no máximo 1 leitura pelo navegador por minuto; quem espera continua pendente sem repetir a Graph API' do
      stub_request(:get, %r{#{GW}/profiles/}).to_return(json({ username: 'x', name: 'X', biography: 'Loja', media: { data: [] } }))
      allow(llm).to receive(:chat).and_return({ 'classe' => 'vende_com_revendedoras', 'decisao' => 'abordar', 'motivo_decisao' => 'Loja' })
      setting.update!(config: setting.config.merge('auto_approach' => false)) # só triagem neste exemplo
      a = prospect(username: 'a.joias')
      b = prospect(username: 'b.joias')
      cycle.step
      expect(a.reload.status).to eq('triado')
      expect(b.reload.status).to eq('pendente_triagem')
      expect(b.dossier).to include('pendente_navegador' => true)
      expect(a_request(:get, %r{#{GW}/profiles/})).to have_been_made.once

      travel_to noon + 61.seconds
      SocialSelling::Cycle.new(setting.reload).step
      expect(b.reload.status).to eq('triado')
      expect(a_request(:get, %r{#{GRAPH}/17841\?.*business_discovery\.username\(b\.joias})).to have_been_made.once
    end

    it 'homelab fora não vira "sem dados": o perfil espera' do
      stub_request(:get, %r{#{GW}/profiles/}).to_raise(Errno::ECONNREFUSED)
      p = prospect
      expect(cycle.triage!(p)).to be_nil
      expect(p.reload.status).to eq('pendente_triagem')
    end
  end

  describe 'fora do ICP -> card de contato em Perdido' do
    it 'cria contato sem conversa e card na etapa Perdido com o motivo; "abordar mesmo assim" tira de Perdido' do
      allow_any_instance_of(SocialSelling::Triage).to receive(:call)
        .and_return(dossier.merge('classe' => 'nao_vende', 'decisao' => 'nao_abordar', 'motivo_decisao' => 'agência de marketing'))
      p = prospect
      cycle.triage!(p)
      p.reload
      expect(p.status).to eq('nao_abordar')
      expect(p.lost_reason).to include('agência de marketing')
      expect(p.lost_at).to be_present
      contact = p.contact
      expect(contact.additional_attributes['social_instagram_user_name']).to eq('ana.semijoias')
      expect(contact.conversations).to be_empty
      item = PipelineItem.find(p.pipeline_item_id)
      expect(item.pipeline_stage_id).to eq(stages['perdido'].id)
      expect(item.conversation_id).to be_nil
      expect(item.contact_id).to eq(contact.id)
      expect(item.notes).to include('agência de marketing')

      SocialSelling::Pipeline.reopen(setting, p)
      p.clear_lost
      p.save!
      expect(PipelineItem.where(id: item.id)).to be_empty
      expect(p.reload.pipeline_stage).to be_nil
    end

    it 'quando a pessoa escreve, o contato do canal assume (fusão) e o card vai junto para a conversa' do
      allow_any_instance_of(SocialSelling::Triage).to receive(:call)
        .and_return(dossier.merge('decisao' => 'nao_abordar', 'classe' => 'nao_vende', 'motivo_decisao' => 'cliente final'))
      p = prospect
      cycle.triage!(p)
      card_contact = p.reload.contact
      item_id = p.pipeline_item_id

      contact, ci = ig_contact('ana.semijoias')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact)
      SocialSelling::Sender.new(setting).link(p)
      SocialSelling::Pipeline.move(setting, p, 'qualificacao')
      p.save!

      expect(Contact.where(id: card_contact.id)).to be_empty
      expect(p.reload.contact_id).to eq(contact.id)
      item = PipelineItem.find(item_id)
      expect(item.conversation_id).to eq(conv.id)
      expect(item.pipeline_stage_id).to eq(stages['qualificacao'].id)
    end
  end

  describe 'abertura nos 3 caminhos' do
    it '1) conversa com janela aberta -> API oficial (canal api)' do
      allow(SocialSelling::ExistingConversation).to receive(:source).and_return(nil) # regra testada em existing_conversation_spec
      contact, ci = ig_contact('ana.semijoias')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 1.hour)
      p = queued
      expect(cycle.open!(p)['action']).to eq('abertura')
      expect(p.reload.opening_channel).to eq('api')
      expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
    end

    it '2) sem janela -> navegador, com chave = id do prospect, contadores e card em Novo Lead' do
      stub = stub_request(:post, "#{GW}/messages")
             .with(body: hash_including('username' => 'ana.semijoias', 'text' => opening))
             .to_return(json({ status: 'enviado', thread_id: '3402' }))
      p = queued
      res = cycle.open!(p)
      expect(res['action']).to eq('abertura')
      expect(stub).to have_been_requested.once
      expect(a_request(:post, "#{GW}/messages").with { |req| JSON.parse(req.body)['idempotency_key'] == p.id }).to have_been_made.once
      p.reload
      expect(p).to have_attributes(status: 'abordado', opening_channel: 'navegador', opening_uncertain: false, browser_thread_id: '3402')
      expect(p.approached_at).to be_present
      expect(p.events.map { |e| e['type'] }).to include('abertura_navegador')
      expect(setting.reload.counters).to include('openings' => 1, 'browser_openings' => 1)
      expect(PipelineItem.find(p.pipeline_item_id).pipeline_stage_id).to eq(stages['novo'].id)
      expect(cycle.open!(p.reload)['action']).to eq('ja_abordado')
      expect(stub).to have_been_requested.once
    end

    it 'OpenJob ("Enviar agora" da tela) envia pelo navegador com o lease da caixa; lease ocupado reagenda' do
      stub_send(thread_id: '5')
      p = queued
      setting.acquire_lease!
      expect { SocialSelling::OpenJob.perform_now(p.id) }.to have_enqueued_job(SocialSelling::OpenJob).with(p.id, 2)
      expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
      setting.release_lease!
      SocialSelling::OpenJob.perform_now(p.id)
      expect(p.reload).to have_attributes(status: 'abordado', opening_channel: 'navegador')
      expect(p.events.last['text']).to include('manual pela tela')
      expect(setting.reload.running_until).to be_nil
    end

    it '3) navegador não configurado -> abordagem_manual com a mensagem pronta' do
      p = queued
      ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: nil) do
        expect(SocialSelling::Cycle.new(setting.reload).open!(p)['action']).to eq('abordagem_manual')
      end
      expect(p.reload.status).to eq('abordagem_manual')
    end

    it 'envio incerto conta como enviado e sinaliza para conferir' do
      stub_send(status: 'incerto', motivo: 'envio_nao_confirmado', thread_id: '9')
      p = queued
      cycle.open!(p)
      p.reload
      expect(p).to have_attributes(status: 'abordado', opening_uncertain: true, opening_channel: 'navegador')
      expect(p.events.map { |e| e['type'] }).to include('envio_incerto')
    end

    it 'nao_enviado desfaz a reserva (nada saiu) e 3 falhas seguidas pausam só o navegador, com volta manual' do
      stub_send(status: 'nao_enviado', motivo: 'usuario_nao_encontrado')
      3.times do |i|
        p = queued(username: "pessoa#{i}")
        SocialSelling::Cycle.new(setting.reload).open!(p)
        expect(p.reload).to have_attributes(status: 'erro', error_code: 'navegador_usuario_nao_encontrado', approached_at: nil)
      end
      setting.reload
      expect(setting.browser_paused?).to be(true)
      expect(setting.state_for('browser')['manual_resume']).to be(true)
      expect(setting.paused_reason).to be_nil

      stub_request(:get, "#{GW}/status").to_return(json({ session: 'ok', account: 'incon.vendas', busy: false }))
      SocialSelling::Browser.check!(setting, force: true)
      expect(setting.reload.browser_paused?).to be(true) # /status ok não basta
      stub_request(:post, "#{GW}/session/confirm").to_return(json({ session: 'ok', account: 'incon.vendas', busy: false }))
      SocialSelling::Browser.check!(setting, confirm: true)
      expect(setting.reload.browser_paused?).to be(false)
    end

    it 'timeout no envio -> verificando_envio; a mesma chave é repetida e o resultado original fecha a abertura' do
      stub_request(:post, "#{GW}/messages").to_raise(Net::ReadTimeout).then.to_return(json({ status: 'enviado', thread_id: '7' }))
      p = queued
      expect(cycle.open!(p)['action']).to eq('verificando_envio')
      expect(p.reload).to have_attributes(status: 'verificando_envio', opening_channel: 'navegador')
      expect(p.approached_at).to be_present # reserva mantida: nada de abrir por outro caminho

      res = SocialSelling::Cycle.new(setting.reload).step
      expect(res['action']).to eq('abertura')
      expect(p.reload).to have_attributes(status: 'abordado', browser_thread_id: '7')
      expect(a_request(:post, "#{GW}/messages").with { |req| JSON.parse(req.body)['idempotency_key'] == p.id }).to have_been_made.twice
    end

    it 'limite do navegador no dia: no ciclo a pessoa espera na fila; quem tem janela sai pela API' do
      allow(SocialSelling::ExistingConversation).to receive(:source).and_return(nil) # regra testada em existing_conversation_spec
      setting.update!(config: setting.config.merge('browser_openings_per_day' => 1))
      setting.bump!('browser_openings', true)
      waiting = queued(username: 'sem.janela')
      contact, ci = ig_contact('com.janela')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 1.hour)
      with_window = queued(username: 'com.janela', last_incoming_at: noon - 1.hour)
      SocialSellingProspect.where(id: waiting.id).update_all(updated_at: noon - 1.hour) # o sem janela é o 1º da fila

      res = SocialSelling::Cycle.new(setting.reload).step
      expect(res['action']).to eq('abertura')
      expect(with_window.reload.opening_channel).to eq('api')
      expect(waiting.reload.status).to eq('triado')

      setting.update_columns(next_send_at: nil)
      expect(SocialSelling::Cycle.new(setting.reload).step['action']).to eq('aguardando_navegador')
      expect(waiting.reload.status).to eq('triado')
    end
  end

  describe '423 no envio' do
    it 'pausa só as aberturas pelo navegador, avisa e volta quando o /status estiver ok' do
      stub_request(:post, "#{GW}/messages").to_return(json({ erro: 'sessao_bloqueada', session: 'bloqueada', motivo: 'login_necessario' }, 423))
      p = queued
      expect do
        expect(cycle.open!(p)['action']).to eq('navegador_bloqueado')
      end.to have_enqueued_mail(AdministratorNotifications::ChannelNotificationsMailer, :social_selling_browser_blocked)
      expect(p.reload).to have_attributes(status: 'triado', approached_at: nil)
      setting.reload
      expect(setting.browser_paused?).to be(true)
      expect(setting.state_for('browser')['motivo']).to eq('login_necessario')
      expect(setting.paused_reason).to be_nil

      setting.update_columns(next_send_at: nil)
      expect(SocialSelling::Cycle.new(setting.reload).step['action']).to eq('aguardando_navegador')

      stub_request(:get, "#{GW}/status").to_return(json({ session: 'ok', account: 'incon.vendas', busy: false }))
      stub_request(:get, %r{#{GRAPH}/17841\?.*fields=followers_count}).to_return(json({ followers_count: 0 }))
      stub_request(:get, "#{GW}/followers").to_return(json({ count: 0, complete: true, followers: [] }))
      travel_to noon + 3.minutes
      SocialSelling::FollowerSyncJob.perform_now
      expect(setting.reload.browser_paused?).to be(false)
    end
  end

  describe 'ligar a DM enviada pelo navegador à conversa da Evo' do
    def browser_opened
      stub_send(thread_id: '1')
      p = queued
      cycle.open!(p)
      p.reload
    end

    it 'eco presente: a conversa criada pelo eco é encontrada e nada é duplicado' do
      p = browser_opened
      contact, ci = ig_contact('ana.semijoias')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :outgoing, content: opening, source_id: 'mid.eco') # eco (is_echo)

      SocialSelling::Cycle.new(setting.reload).step
      p.reload
      expect(p.conversation_id).to eq(conv.id)
      expect(p.opening_injected_at).to be_present
      expect(conv.messages.outgoing.count).to eq(1)
      expect(p.events.map { |e| e['type'] }).to include('eco')
    end

    it 'eco ausente: na primeira resposta a abertura entra na conversa (antes da resposta) sem ir para a Meta' do
      p = browser_opened
      contact, ci = ig_contact('ana.semijoias')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      travel_to noon + 10.minutes
      reply = conv.messages.create!(inbox: box, message_type: :incoming, content: 'Trabalho sim!', sender: contact)

      p.reload
      expect(p.conversation_id).to eq(conv.id)
      expect(p.opening_injected_at).to be_present
      injected = conv.messages.outgoing.sole
      expect(injected.content).to eq(opening)
      expect(injected.source_id).to eq("social_selling_navegador:#{p.id}")
      expect(injected.created_at).to be < reply.created_at
      expect(p.events.map { |e| e['type'] }).to include('abertura_registrada')

      SocialSelling::Cycle.new(setting.reload).step
      expect(p.reload.status).to eq('respondeu')
      expect(conv.messages.outgoing.count).to eq(1)
      expect(PipelineItem.find(p.pipeline_item_id)).to have_attributes(conversation_id: conv.id, pipeline_stage_id: stages['qualificacao'].id)
    end
  end

  describe 'revisão integrada (etapa 4)' do
    it 'contrato: 422 de chave reutilizada vira KeyReused; 502 num POST é incerto e num GET é homelab fora' do
      gateway = SocialSelling::Gateway.new(setting)
      stub_request(:post, "#{GW}/messages").to_return(json({ erro: 'idempotency_key_reutilizada' }, 422))
      expect { gateway.send_message(username: 'ana', text: 'Oi', idempotency_key: 'k') }.to raise_error(SocialSelling::Gateway::KeyReused)
      stub_request(:post, "#{GW}/messages").to_return(status: 502, body: '<html>Bad gateway</html>')
      expect { gateway.send_message(username: 'ana', text: 'Oi', idempotency_key: 'k') }.to raise_error(SocialSelling::Gateway::Uncertain)
      stub_request(:get, "#{GW}/status").to_return(status: 502, body: '<html>Bad gateway</html>')
      expect { gateway.status }.to raise_error(SocialSelling::Gateway::Unavailable)
    end

    it 'chave já usada com outro texto (mensagem editada durante a conferência) nunca desfaz a reserva' do
      stub_request(:post, "#{GW}/messages").to_return(json({ erro: 'idempotency_key_reutilizada' }, 422))
      p = queued(status: 'verificando_envio', approached_at: noon - 5.minutes, opening_channel: 'navegador')
      res = SocialSelling::Cycle.new(setting.reload).step
      expect(res['action']).to eq('abertura')
      p.reload
      expect(p).to have_attributes(status: 'abordado', opening_uncertain: true, opening_channel: 'navegador')
      expect(p.approached_at).to be_present
      expect(setting.reload.browser_paused?).to be(false)
    end

    it 'homelab fora durante a conferência de um envio não segura o follow-up pela API' do
      stub_request(:post, "#{GW}/messages").to_raise(Errno::ECONNREFUSED)
      checking = queued(username: 'conferindo', status: 'verificando_envio', approached_at: noon - 5.minutes, opening_channel: 'navegador')
      contact, ci = ig_contact('ana.semijoias')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 20.hours)
      waiting = queued(status: 'abordado', approached_at: noon - 19.hours, last_outgoing_at: noon - 19.hours,
                       last_incoming_at: noon - 20.hours, conversation: conv, contact: contact, opening_channel: 'api')

      res = SocialSelling::Cycle.new(setting.reload).step
      expect(res['action']).to eq('followup')
      expect(waiting.reload.followups_sent).to eq(1)
      expect(checking.reload).to have_attributes(status: 'verificando_envio')
      expect(checking.approached_at).to be_present
    end

    it 'o navegador nunca envia fora do horário, nem pelo "Enviar agora" da tela' do
      stub_send
      travel_to Time.zone.parse('2026-12-11 01:30:00 UTC') # 22:30 em Brasília
      p = queued
      res = SocialSelling::Cycle.new(setting.reload).open!(p, manual: true)
      expect(res['action']).to eq('abordagem_manual')
      expect(p.reload).to have_attributes(status: 'abordagem_manual', approached_at: nil)
      expect(a_request(:post, "#{GW}/messages")).not_to have_been_made

      other = queued(username: 'outra.pessoa')
      SocialSelling::OpenJob.perform_now(other.id)
      expect(other.reload.status).to eq('abordagem_manual')
      expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
    end

    it 'OpenJob não envia a quem foi pulado ou ficou fora do perfil enquanto esperava a vez' do
      setting
      stub_send
      skipped = queued(status: 'pulado')
      lost = queued(username: 'agencia.x', status: 'nao_abordar')
      SocialSelling::OpenJob.perform_now(skipped.id)
      SocialSelling::OpenJob.perform_now(lost.id)
      expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
      expect(skipped.reload.approached_at).to be_nil
    end

    it 'perfil de agência lido pelo navegador (categoria/nome) nunca é abordado, mesmo com bio vazia' do
      base = { 'fonte' => 'navegador', 'classe' => 'inconclusivo', 'decisao' => 'abordar', 'motivo_decisao' => 'perfil cuidado',
               'bio' => '' }
      expect(SocialSelling::Decision.call(base.merge('categoria' => 'Agência de marketing')).first).to be(false)
      expect(SocialSelling::Decision.call(base.merge('nome_perfil' => 'Tráfego Pago com a Bia')).first).to be(false)
      expect(SocialSelling::Decision.call(base.merge('nome_perfil' => 'Ana Souza')).first).to be(true)
    end
  end

  describe 'revisão dos PRs (etapa 6)' do
    describe 'destino do token do gateway' do
      it 'o Bearer só vai para a origem HTTPS do servidor (SOCIAL_SELLING_GATEWAY_URL), nunca para a URL da tela' do
        setting.update_columns(config: setting.config.merge('gateway_url' => 'https://evil.example'))
        stub_request(:get, "#{GW}/status").to_return(json({ session: 'ok', account: 'incon.vendas', busy: false }))
        evil = stub_request(:any, /evil\.example/)
        expect(SocialSelling::Gateway.new(setting.reload).status['session']).to eq('ok')
        expect(evil).not_to have_been_requested
        expect(SocialSelling::Gateway.base_url).to eq(GW)
      end

      it 'recusa http, credenciais na URL e endereço sem host antes de montar a requisição' do
        ['http://ig-gateway.test', 'https://user:pass@ig-gateway.test', 'ig-gateway.test', 'https://', 'ftp://ig-gateway.test',
         'https://ig-gateway.test/?x=1', ''].each do |bad|
          ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: bad) do
            expect(SocialSelling::Gateway.configured?(setting)).to be(false)
            expect { SocialSelling::Gateway.new(setting).status }
              .to raise_error(SocialSelling::Gateway::Error) { |e| expect(e.code).to eq('gateway_nao_configurado') }
          end
        end
        expect(a_request(:any, /ig-gateway\.test/)).not_to have_been_made
      end
    end

    describe 'etiqueta ia-desativada no envio pelo navegador' do
      def labeled_conversation
        contact, ci = ig_contact('ana.semijoias')
        conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
        conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 3.days)
        conv.add_labels(['ia-desativada'])
        conv
      end

      it 'conversa etiquetada e janela fechada: não escolhe o navegador nem manda nada' do
        stub_send
        labeled_conversation
        p = queued
        res = cycle.open!(p)
        expect(res['action']).to eq('ia_desativada')
        expect(p.reload).to have_attributes(status: 'ia_desativada', approached_at: nil)
        expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
      end

      it 'etiqueta colocada depois do "Enviar agora": o OpenJob confere de novo e não envia' do
        stub_send
        p = queued
        expect(cycle.open!(p, manual: true, browser_async: true)['action']).to eq('abertura_agendada')
        labeled_conversation
        SocialSelling::OpenJob.perform_now(p.id)
        expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
        expect(p.reload).to have_attributes(status: 'ia_desativada', approached_at: nil)
      end

      it 'etiqueta durante a conferência de um envio: não repete o pedido e pede conferência manual' do
        stub_send
        p = queued(status: 'verificando_envio', approached_at: noon - 5.minutes, opening_channel: 'navegador')
        labeled_conversation
        SocialSelling::Cycle.new(setting.reload).step
        expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
        expect(p.reload).to have_attributes(status: 'ia_desativada', opening_uncertain: true)
        expect(p.approached_at).to be_present
      end
    end

    describe 'reserva e estado recuperável antes de chamar o gateway' do
      it 'grava approached_at e verificando_envio juntos antes do POST' do
        p = queued
        seen = nil
        stub_request(:post, "#{GW}/messages").to_return do |_req|
          row = SocialSellingProspect.find(p.id)
          seen = [row.status, row.approached_at.present?, row.opening_channel]
          json({ status: 'enviado', thread_id: '1' })
        end
        cycle.open!(p)
        expect(seen).to eq(['verificando_envio', true, 'navegador'])
        expect(p.reload.status).to eq('abordado')
      end

      it 'worker cai durante o POST: o próximo passo retoma com a mesma chave' do
        crash = Class.new(Exception) # rubocop:disable Lint/InheritException
        p = queued
        stub_request(:post, "#{GW}/messages").to_raise(crash).then.to_return(json({ status: 'enviado', thread_id: '8' }))
        expect { cycle.open!(p) }.to raise_error(crash)
        expect(p.reload).to have_attributes(status: 'verificando_envio', opening_channel: 'navegador')
        expect(p.approached_at).to be_present

        setting.release_lease!
        res = SocialSelling::Cycle.new(setting.reload).step
        expect(res['action']).to eq('abertura')
        expect(p.reload).to have_attributes(status: 'abordado', browser_thread_id: '8')
        keys = []
        expect(a_request(:post, "#{GW}/messages").with { |req| keys << JSON.parse(req.body)['idempotency_key'] }).to have_been_made.twice
        expect(keys.uniq).to eq([p.id])
      end

      it 'navegador ocupado ou fora na primeira tentativa: nada saiu, a reserva é desfeita' do
        stub_request(:post, "#{GW}/messages").to_return(json({ erro: 'ocupado' }, 409))
        p = queued
        expect(cycle.open!(p)['action']).to eq('navegador_ocupado')
        expect(p.reload).to have_attributes(status: 'triado', approached_at: nil, opening_channel: nil)
      end
    end

    describe 'eco da abertura na conversa' do
      def browser_opened
        stub_send(thread_id: '1')
        p = queued
        cycle.open!(p)
        p.reload
      end

      def echo_conversation
        contact, ci = ig_contact('ana.semijoias') # fase 0: o eco cria contato com social_instagram_user_name + conversa
        Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      end

      it 'resposta de atendente com outro conteúdo não é tomada como eco' do
        p = browser_opened
        conv = echo_conversation
        conv.messages.create!(inbox: box, message_type: :outgoing, content: 'Oi! Sou a Júlia do time.', sender: user)
        SocialSelling::Cycle.new(setting.reload).step
        p.reload
        expect(p.events.map { |e| e['type'] }).to include('abertura_registrada')
        expect(p.events.map { |e| e['type'] }).not_to include('eco')
        injected = conv.messages.outgoing.find_by(source_id: "social_selling_navegador:#{p.id}")
        expect(injected.content).to eq(opening)
        expect(p.last_message_id).to eq(injected.id)
      end

      it 'eco com o mesmo texto (quebras de linha normalizadas) na janela da abertura é aceito' do
        p = browser_opened
        conv = echo_conversation
        conv.messages.create!(inbox: box, message_type: :outgoing, content: 'Resposta antiga', sender: user, created_at: noon - 2.minutes)
        echo = conv.messages.create!(inbox: box, message_type: :outgoing, content: "#{opening.gsub("\n", "\r\n")}  ", source_id: 'mid.eco')
        SocialSelling::Cycle.new(setting.reload).step
        p.reload
        expect(p.events.map { |e| e['type'] }).to include('eco')
        expect(p.last_message_id).to eq(echo.id)
        expect(conv.messages.outgoing.count).to eq(2)
      end

      it 'mensagem igual muito antes da abertura não é o eco' do
        p = browser_opened
        conv = echo_conversation
        conv.messages.create!(inbox: box, message_type: :outgoing, content: opening, source_id: 'mid.velho', created_at: noon - 3.days)
        SocialSelling::Cycle.new(setting.reload).step
        expect(p.reload.events.map { |e| e['type'] }).to include('abertura_registrada')
      end
    end

    describe 'contas excluídas antes de qualquer envio' do
      def exclude!(name)
        setting.update!(config: setting.config.merge('exclude_usernames' => [name]))
      end

      it 'quem já estava na fila não é aberto pelo ciclo e sai da fila' do
        stub_send
        p = queued
        exclude!('Ana.Semijoias')
        SocialSelling::Cycle.new(setting.reload).step
        expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
        expect(p.reload).to have_attributes(status: 'pulado', approached_at: nil)
        expect(p.events.last['type']).to eq('excluido')
      end

      it '"Enviar agora" e OpenJob já agendado também respeitam a lista' do
        stub_send
        p = queued
        expect(cycle.open!(p, manual: true, browser_async: true)['action']).to eq('abertura_agendada')
        exclude!('ana.semijoias')
        SocialSelling::OpenJob.perform_now(p.id)
        expect(a_request(:post, "#{GW}/messages")).not_to have_been_made
        expect(p.reload.status).to eq('pulado')

        other = queued(username: 'bia')
        exclude!('bia')
        expect(SocialSelling::Cycle.new(setting.reload).open!(other, manual: true)['action']).to eq('excluido')
      end

      it 'follow-up também não sai para conta excluída' do
        contact, ci = ig_contact('ana.semijoias')
        conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
        conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 20.hours)
        p = queued(status: 'abordado', approached_at: noon - 19.hours, last_outgoing_at: noon - 19.hours,
                   last_incoming_at: noon - 20.hours, conversation: conv, contact: contact, opening_channel: 'api')
        exclude!('ana.semijoias')
        SocialSelling::Cycle.new(setting.reload).step
        expect(p.reload.followups_sent).to eq(0)
        expect(conv.messages.outgoing.count).to eq(0)
      end
    end

    describe 'leitura de seguidores incompleta' do
      let(:sync) { SocialSelling::FollowerSync.new(setting.reload) }

      before { stub_request(:get, %r{#{GRAPH}/17841\?.*fields=followers_count}).to_return(json({ followers_count: 3, id: '17841' })) }

      it 'importação inicial só conclui com complete: true; parcial guarda o que leu e lê de novo depois' do
        stub_request(:get, "#{GW}/followers")
          .to_return(json({ count: 1, complete: false, motivo: 'teto_atingido', followers: [{ username: 'ana.semijoias' }] }))
          .then.to_return(json({ count: 3, complete: true, followers: [{ username: 'ana.semijoias' }, { username: 'bia' }, { username: 'carla' }] }))
        st = sync.call
        expect(st).to include('last_result' => 'leitura_parcial', 'partial_reason' => 'teto_atingido')
        expect(st['imported_at']).to be_nil
        expect(st['last_full_read_at']).to be_nil
        expect(st['known_count']).to be_nil
        expect(SocialSellingProspect.where(inbox: box).pluck(:origin)).to eq(['seguidor_existente'])

        SocialSellingProspect.update_all(status: 'abordado', approached_at: noon) # fila vazia
        travel_to noon + 11.minutes
        expect(SocialSelling::FollowerSync.new(setting.reload).call['last_result']).to eq('aguardando_releitura')
        travel_to noon + 61.minutes
        st = SocialSelling::FollowerSync.new(setting.reload).call
        expect(st['last_result']).to eq('importacao_inicial')
        expect(st['imported_at']).to be_present
        expect(st['partial_reason']).to be_nil
        expect(SocialSellingProspect.where(inbox: box).pluck(:origin).uniq).to eq(['seguidor_existente']) # ninguém vira "novo"
        expect(SocialSellingProspect.where(inbox: box).count).to eq(3)
      end
    end
  end
end
