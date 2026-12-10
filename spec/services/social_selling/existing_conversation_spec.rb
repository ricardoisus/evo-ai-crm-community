require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

# Etapa 9 (10/12/2026): quem já conversa com a conta (Direct do Instagram ou mensagens na Evo) nunca recebe "primeira
# mensagem"; a triagem não trava quando os primeiros da fila esperam o navegador.
RSpec.describe 'Social Selling: conversa existente e fila da triagem' do
  include ActiveJob::TestHelper

  GW_EC = 'https://ig-gateway.test'.freeze

  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:user) { User.create!(name: 'Ricardo', email: "r#{SecureRandom.hex(3)}@ex.com") }
  let(:setting) do
    SocialSellingSetting.create!(inbox: box, enabled: true,
                                 config: { 'sender_user_id' => user.id, 'opening_interval_min' => [3, 8], 'ig_business_id' => '17841' })
  end
  let(:noon) { Time.zone.parse('2026-12-10 15:00:00 UTC') }
  let(:dossier) { { 'fonte' => 'navegador', 'classe' => 'inconclusivo', 'decisao' => 'abordar', 'motivo_decisao' => 'x', 'gancho' => '', 'sinais' => [] } }
  let(:opening) { "Oi, Ana!\n\nHoje você trabalha com revendedoras?" }

  def json(body, status = 200)
    { status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  def prospect(username, attrs = {})
    SocialSellingProspect.create!({ inbox: box, username: username, origin: 'seguidor_existente' }.merge(attrs))
  end

  def thread(username, key)
    { username: username, full_name: username, thread_key: key, thread_id: "t#{key}", folder: 'INBOX', is_group: false,
      last_activity_at: '2026-12-10T12:00:00.000Z', usernames: [username] }
  end

  def stub_threads(threads, complete: true, motivo: nil)
    stub_request(:get, "#{GW_EC}/threads?max=2000")
      .to_return(json({ count: threads.size, complete: complete, motivo: motivo, threads: threads, read_at: noon.iso8601 }.compact))
  end

  before do
    Current.reset
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
    allow(SocialSelling::Gateway).to receive(:token).and_return('segredo-do-gateway')
    allow(SocialSelling::ProfileFetcher).to receive(:token).and_return('graph-token')
    allow_any_instance_of(SocialSelling::OpeningWriter).to receive(:call).and_return(opening)
    travel_to noon
  end

  around { |ex| ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: GW_EC) { ex.run } }

  after { WebMock.reset! }

  describe SocialSelling::DirectSync do
    it 'guarda as conversas do Direct, tira da fila quem já conversa e libera o navegador' do
      thais = prospect('thaisoliveira.semijoias')
      outra = prospect('nova.pessoa')
      abordado = prospect('ja.abordada', status: 'abordado', approached_at: 1.day.ago)
      stub_threads([thread('ThaisOliveira.Semijoias', '104189'), thread('ja.abordada', '2'),
                    thread('grupo', '3').merge(is_group: true)])
      expect(SocialSelling::DirectSync.fresh?(setting)).to be false

      SocialSelling::DirectSync.new(setting).call

      expect(SocialSellingDirectThread.where(inbox_id: box.id).pluck(:username, :thread_key))
        .to contain_exactly(['thaisoliveira.semijoias', '104189'], ['ja.abordada', '2'])
      expect(thais.reload.status).to eq('conversa_existente')
      expect(thais.events.last['type']).to eq('conversa_existente')
      expect(outra.reload.status).to eq('pendente_triagem')
      expect(abordado.reload.status).to eq('abordado') # quem o Social Selling já abordou não muda
      st = setting.reload.state_for('direct_sync')
      expect(st).to include('count' => 2, 'complete' => true, 'marked' => 1, 'last_result' => 'lido')
      expect(SocialSelling::DirectSync.fresh?(setting)).to be true

      # só roda de novo depois do intervalo
      SocialSelling::DirectSync.new(setting.reload).call
      expect(a_request(:get, "#{GW_EC}/threads?max=2000")).to have_been_made.once
    end

    it 'lista parcial: grava quem apareceu, não libera o navegador e tenta de novo em 1 h' do
      p = prospect('ana.semijoias')
      stub_threads([thread('ana.semijoias', '9')], complete: false, motivo: 'paginacao_interrompida')
      SocialSelling::DirectSync.new(setting).call
      expect(p.reload.status).to eq('conversa_existente')
      st = setting.reload.state_for('direct_sync')
      expect(st).to include('complete' => false, 'motivo' => 'paginacao_interrompida', 'last_result' => 'leitura_parcial')
      expect(Time.zone.parse(st['next_at'])).to be_within(1.minute).of(noon + 1.hour)
      expect(SocialSelling::DirectSync.fresh?(setting)).to be false
    end

    it 'navegador ocupado, homelab fora e sessão bloqueada não quebram nada' do
      stub_request(:get, "#{GW_EC}/threads?max=2000").to_return(json({ erro: 'ocupado' }, 409))
      SocialSelling::DirectSync.new(setting).call
      expect(setting.reload.state_for('direct_sync')['last_result']).to eq('navegador_ocupado')

      stub_request(:get, "#{GW_EC}/threads?max=2000").to_return(json({ erro: 'sessao_bloqueada', motivo: 'checkpoint' }, 423))
      SocialSelling::DirectSync.new(setting.reload).call(force: true)
      expect(setting.reload.state_for('direct_sync')['last_result']).to eq('navegador_bloqueado')
      expect(setting.browser_paused?).to be true
    end

    it 'o job por minuto chama a leitura do Direct e o botão força na hora' do
      stub_request(:get, %r{#{GW_EC}/followers}).to_return(json({ erro: 'ocupado' }, 409))
      stub_request(:get, "#{GW_EC}/status").to_return(json({ session: 'ok', account: 'incon.vendas', busy: false }))
      stub_threads([])
      setting
      SocialSelling::FollowerSyncJob.perform_now
      expect(a_request(:get, "#{GW_EC}/threads?max=2000")).to have_been_made.once
      SocialSelling::DirectSyncJob.perform_now(box.id)
      expect(a_request(:get, "#{GW_EC}/threads?max=2000")).to have_been_made.twice
    end
  end

  describe 'nenhuma primeira mensagem a quem já conversa' do
    before { setting.write_state!('direct_sync', { 'last_complete_at' => noon.iso8601 }) }

    it 'open! (ciclo, OpenJob, "Enviar agora") não envia a quem está na lista do Direct' do
      SocialSellingDirectThread.create!(inbox: box, username: 'ana.semijoias', thread_key: '7', seen_at: noon)
      p = prospect('ana.semijoias', status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
      res = SocialSelling::Cycle.new(setting.reload).open!(p, manual: true)
      expect(res['action']).to eq('conversa_existente')
      expect(p.reload).to have_attributes(status: 'conversa_existente', approached_at: nil)
      expect(a_request(:post, "#{GW_EC}/messages")).not_to have_been_made
    end

    it 'quem já tem mensagens na Evo também não recebe abertura e fica ligado à conversa' do
      contact = Contact.create!(name: 'Ana', additional_attributes: { 'social_instagram_user_name' => 'ana.semijoias' })
      ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 1.hour)
      p = prospect('ana.semijoias', status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)

      SocialSelling::Cycle.new(setting.reload).step
      expect(p.reload).to have_attributes(status: 'conversa_existente', conversation_id: conv.id, contact_id: contact.id)
      expect(conv.messages.outgoing.count).to eq(0)
      expect(SocialSellingProspect::SITUATIONS['conversa_existente']).to eq(['conversa_existente'])
    end

    it 'pendente de triagem com conversa sai da fila sem gastar triagem' do
      SocialSellingDirectThread.create!(inbox: box, username: 'ana.semijoias', thread_key: '7', seen_at: noon)
      p = prospect('ana.semijoias')
      expect_any_instance_of(SocialSelling::Triage).not_to receive(:call)
      SocialSelling::Cycle.new(setting.reload).step
      expect(p.reload.status).to eq('conversa_existente')
    end

    it 'sem leitura completa recente do Direct, o navegador não abre conversa' do
      setting.write_state!('direct_sync', { 'last_complete_at' => (noon - 2.days).iso8601 })
      allow(SocialSelling::Gateway).to receive(:configured?).and_return(true)
      p = prospect('ana.semijoias', status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
      res = SocialSelling::Cycle.new(setting.reload).open!(p)
      expect(res['action']).to eq('aguardando_navegador')
      expect(res['detail']).to include('conversas do Direct')
      expect(a_request(:post, "#{GW_EC}/messages")).not_to have_been_made
    end

    it 'religar a IA (tirar a etiqueta) devolve o prospect à situação anterior' do
      contact = Contact.create!(name: 'Ana', additional_attributes: { 'social_instagram_user_name' => 'ana.semijoias' })
      ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :outgoing, content: opening, created_at: noon - 2.hours)
      conv.add_labels(['ia-desativada'])
      p = prospect('ana.semijoias', status: 'abordado', approached_at: noon - 2.hours, last_outgoing_at: noon - 2.hours,
                                    contact: contact, conversation: conv)
      SocialSelling::Cycle.new(setting.reload).step
      expect(p.reload.status).to eq('ia_desativada')

      conv.update_labels([])
      SocialSelling::Cycle.new(setting.reload).step
      expect(p.reload.status).to eq('abordado')
      expect(p.events.map { |e| e['type'] }).to include('ia_reativada')
    end
  end

  describe 'triagem: quem espera o navegador não trava a fila' do
    it 'pula os que esperam a vez do navegador e tria os que a Graph API resolve' do
      setting.write_state!('direct_sync', { 'last_complete_at' => noon.iso8601 })
      allow(SocialSelling::Gateway).to receive(:configured?).and_return(true)
      setting.claim_slot!(SocialSelling::Triage::GATEWAY_SLOT, 60) # vaga do minuto já usada
      waiting = Array.new(12) do |i|
        prospect("perfil.pessoal#{i}", dossier: { 'pendente_navegador' => true, 'erro_graph' => 'graph_recusou' },
                                       created_at: noon - 2.hours + i.seconds)
      end
      business = Array.new(4) { |i| prospect("marca#{i}", created_at: noon - 1.hour + i.seconds) }
      allow_any_instance_of(SocialSelling::Triage).to receive(:call) do |_triage, p|
        raise SocialSelling::Triage::Deferred.new('aguardando_vez_do_navegador', 'graph_recusou') if p.username.start_with?('perfil')

        dossier.merge('decisao' => 'nao_abordar', 'classe' => 'nao_vende', 'motivo_decisao' => 'loja de roupas')
      end

      res = SocialSelling::Cycle.new(setting.reload).step
      expect(res['action']).not_to eq('nada_a_fazer')
      expect(business.map { |p| p.reload.status }.count { |s| s != 'pendente_triagem' }).to eq(3)
      expect(waiting.map { |p| p.reload.status }.uniq).to eq(['pendente_triagem'])
    end

    it 'só gente esperando o navegador: diz isso em vez de "fila vazia"' do
      allow(SocialSelling::Gateway).to receive(:configured?).and_return(true)
      prospect('perfil.pessoal', dossier: { 'pendente_navegador' => true })
      allow_any_instance_of(SocialSelling::Triage).to receive(:call).and_raise(SocialSelling::Triage::Deferred.new('aguardando_vez_do_navegador'))
      res = SocialSelling::Cycle.new(setting.reload).step
      expect(res['action']).to eq('aguardando_navegador')
      expect(res['detail']).to include('aguardando a vez do navegador')
    end

    it 'guarda o consumo de tokens da triagem no dossiê' do
      stub_request(:get, %r{graph\.facebook\.com}).to_return(json({ business_discovery: { username: 'marca', name: 'Marca', biography: 'Semijoias', followers_count: 10, media: { data: [] } } }))
      llm = instance_double(SocialSelling::Llm, chat: dossier.except('fonte'),
                                                last_usage: { 'prompt_tokens' => 1800, 'completion_tokens' => 220, 'total_tokens' => 2020,
                                                              'prompt_tokens_details' => { 'cached_tokens' => 1024 } })
      allow(SocialSelling::Llm).to receive(:new).and_return(llm)
      result = SocialSelling::Triage.new(setting).call(prospect('marca'))
      expect(result['tokens']).to include('entrada' => 1800, 'saida' => 220, 'total' => 2020, 'entrada_em_cache' => 1024)
    end
  end
end
