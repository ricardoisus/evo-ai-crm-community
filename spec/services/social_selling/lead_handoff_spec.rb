require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

# Etapa 10 (10/12/2026): cadastro do lead pelo agente do Instagram — espera de no máximo 5 min pelo e-mail, envio ao
# n8n da Incon (segmento + nota), card em Ganho, IA desligada depois da despedida e e-mail tardio atualizado na Clint.
RSpec.describe SocialSelling::LeadHandoff do
  include ActiveJob::TestHelper

  HOOK = 'https://n8n.test/webhook/lead'.freeze

  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:bot) do
    AgentBot.create!(name: 'Incon - Instagram Social Selling', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x',
                     bot_provider: 'evo_ai', api_key: 'chave-do-agente')
  end
  let!(:abi) { AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending]) }
  let(:pipeline) { Pipeline.create!(name: 'Incon - Instagram Social Selling', pipeline_type: 'sales', created_by: user) }
  let(:user) { User.create!(name: 'Ricardo', email: "r#{SecureRandom.hex(3)}@ex.com") }
  let!(:stages) do
    %w[novo qualificacao ganho perdido].each_with_index.to_h do |key, i|
      [key, PipelineStage.create!(pipeline: pipeline, name: key.capitalize, position: i + 1)]
    end
  end
  let!(:setting) do
    SocialSellingSetting.create!(inbox: box, enabled: true,
                                 config: { 'pipeline_id' => pipeline.id, 'stage_ids' => stages.transform_values(&:id),
                                           'lead_test_usernames' => [] })
  end
  let(:contact) { Contact.create!(name: 'Carla', additional_attributes: { 'social_instagram_user_name' => 'carla.semijoias' }) }
  let(:conversation) do
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
  end
  let!(:prospect) do
    SocialSellingProspect.create!(inbox: box, username: 'carla.semijoias', status: 'respondeu', origin: 'novo_seguidor',
                                  conversation: conversation, contact: contact)
  end
  let(:t0) { Time.zone.parse('2026-12-10 18:00:00 UTC') }
  let(:nota) do
    "Marca/empresa: Carla Semijoias\nProduto/segmento: semijoias\nCidade/UF: Campinas/SP\nSituação atual: 40 revendedoras ativas\n" \
      "Dor/objetivo: entra pouca revendedora\nInteresse/objeções: quer entender o método\nPróximo passo: gerente de contas chama no WhatsApp\n" \
      'Dados faltantes: faturamento'
  end
  let(:lead_args) { { 'nome' => 'Carla', 'segmento' => 'semijoias', 'whatsapp' => '(19) 99876-5432', 'nota' => nota } }
  let(:bodies) { [] }
  let!(:hook) do
    stub_request(:post, HOOK).to_return do |req|
      bodies << JSON.parse(req.body)
      { status: 200, body: { ok: true, enviado: true }.to_json, headers: { 'Content-Type' => 'application/json' } }
    end
  end
  let!(:processor) { stub_request(:post, %r{http://evo_processor:8000/api/v1/sessions/}).to_return(status: 201, body: '{}') }

  before do
    ActiveJob::Base.queue_adapter = :test
    stub_const('ENV', ENV.to_h.merge('SOCIAL_SELLING_LEAD_WEBHOOK_URL' => HOOK, 'SOCIAL_SELLING_LEAD_WEBHOOK_TOKEN' => 'tok'))
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
  end

  def msg(type, at, content, sender = nil)
    conversation.messages.create!(inbox: box, message_type: type, content: content, created_at: at,
                                  sender: sender || (type == :incoming ? contact : bot))
  end

  def handoff(at)
    described_class.new(conversation.reload, bot, now: at)
  end

  def st
    described_class.state(conversation.reload)
  end

  def sent_bodies
    bodies
  end

  describe 'WhatsApp sem e-mail' do
    it 'guarda, pede o e-mail e agenda o envio para 5 min depois' do
      msg(:incoming, t0 - 10.seconds, '19 99876-5432')
      reply = handoff(t0).register!(lead_args)
      expect(reply).to include(status: 'aguardando_email')
      expect(reply[:instrucao]).to include('e-mail')
      expect(st).to include('status' => 'aguardando_email', 'watch' => true)
      expect(Time.zone.parse(st['deliver_at'])).to eq(t0 + 5.minutes)
      job = enqueued_jobs.find { |j| j['job_class'] == 'SocialSelling::LeadJob' }
      expect(job['arguments']).to eq([conversation.id, 'deliver'])
      expect(Time.zone.at(job['scheduled_at'].is_a?(String) ? Time.zone.parse(job['scheduled_at']) : job['scheduled_at'])).to be_within(1.second).of(t0 + 5.minutes)
      expect(hook).not_to have_been_requested
    end

    it 'antes dos 5 min o job não envia; aos 5 min envia ao SDR, move para Ganho e desliga a IA' do
      msg(:incoming, t0 - 10.seconds, '19 99876-5432')
      handoff(t0).register!(lead_args)
      msg(:outgoing, t0 + 20.seconds, 'Obrigado! Me passa seu e-mail para confirmar o cadastro?')

      handoff(t0 + 2.minutes).deliver!('deliver')
      expect(hook).not_to have_been_requested

      handoff(t0 + 5.minutes).deliver!('deliver')
      expect(hook).to have_been_requested.once
      body = sent_bodies.last
      expect(body).to include('whatsapp' => '(19) 99876-5432', 'segmento' => 'semijoias', 'instagram' => '@carla.semijoias',
                              'conversation_id' => conversation.id)
      expect(body).not_to have_key('email')
      expect(body).not_to have_key('teste')
      expect(body['nota']).to start_with("Origem: Instagram Social Selling (@carla.semijoias)\nMarca/empresa: Carla Semijoias")

      expect(st).to include('status' => 'enviado', 'email_sent' => false)
      expect(st['ai_disabled_at']).to be_present # nada pendente do agente: desliga na hora
      expect(conversation.reload.label_list).to include('ia-desativada')
      expect(abi.reload.should_process_conversation?(conversation)).to be false
      note = conversation.messages.where(private: true).last.content
      expect(note).to include('Lead enviado ao time comercial', 'não informado em 5 min', 'Atendimento por IA', 'Campinas/SP')
      expect(prospect.reload).to have_attributes(status: 'ganho', outcome: 'ganho', pipeline_stage: 'ganho')
      expect(PipelineItem.find(prospect.pipeline_item_id).pipeline_stage_id).to eq(stages['ganho'].id)

      handoff(t0 + 6.minutes).deliver!('deliver') # job repetido
      expect(hook).to have_been_requested.once
    end

    it 'e-mail pela ferramenta antes dos 5 min: envia na hora com o e-mail' do
      handoff(t0).register!(lead_args)
      reply = handoff(t0 + 1.minute).register!('email' => 'Carla@Exemplo.com.br ')
      expect(reply).to include(status: 'enviando')
      expect(enqueued_jobs.map { |j| j['arguments'] }).to include([conversation.id, 'deliver'])
      handoff(t0 + 1.minute).deliver!('deliver')
      expect(sent_bodies.last).to include('email' => 'carla@exemplo.com.br', 'whatsapp' => '(19) 99876-5432')
      expect(st).to include('status' => 'enviado', 'email_sent' => true)
      # a ferramenta acabou de ser chamada: espera a despedida do agente para desligar
      expect(st['ai_disabled_at']).to be_nil
      expect(conversation.reload.label_list).to be_empty

      msg(:outgoing, t0 + 70.seconds, 'Perfeito! O gerente de contas te chama no WhatsApp em instantes.')
      described_class.after_bot_reply(conversation.reload)
      expect(conversation.reload.label_list).to include('ia-desativada')
      handoff(t0 + 10.minutes).deliver!('deliver')
      expect(hook).to have_been_requested.once
    end

    it 'e-mail escrito na conversa sem a ferramenta: o vigia envia antes dos 5 min' do
      handoff(t0).register!(lead_args)
      msg(:incoming, t0 + 40.seconds, 'meu email é carla@exemplo.com')
      handoff(t0 + 1.minute).watch!
      expect(sent_bodies.last).to include('email' => 'carla@exemplo.com')
      expect(st['status']).to eq('enviado')
    end

    it 'sem despedida do agente: o vigia desliga a IA no prazo de 3 min' do
      handoff(t0).register!(lead_args.merge('email' => 'carla@exemplo.com'))
      handoff(t0).deliver!('deliver')
      expect(st['ai_disabled_at']).to be_nil
      handoff(t0 + 2.minutes).watch!
      expect(st['ai_disabled_at']).to be_nil
      handoff(t0 + 3.minutes).watch!
      expect(conversation.reload.label_list).to include('ia-desativada')
    end
  end

  describe 'e-mail depois do envio' do
    before do
      msg(:incoming, t0 - 10.seconds, '19 99876-5432')
      handoff(t0).register!(lead_args)
      msg(:outgoing, t0 + 20.seconds, 'Me passa seu e-mail?')
      handoff(t0 + 5.minutes).deliver!('deliver')
    end

    it 'atualiza o contato na Clint pelo n8n (acao atualizar_email), sem lead novo' do
      msg(:incoming, t0 + 8.minutes, 'Desculpa a demora! carla@exemplo.com')
      handoff(t0 + 9.minutes).watch! # detecta
      handoff(t0 + 9.minutes).watch! # atualiza
      update = sent_bodies.find { |b| b['acao'] == 'atualizar_email' }
      expect(update).to include('whatsapp' => '(19) 99876-5432', 'email' => 'carla@exemplo.com')
      expect(sent_bodies.count { |b| b['acao'].nil? }).to eq(1)
      expect(st['email_update']).to include('status' => 'atualizado', 'email' => 'carla@exemplo.com')
      expect(conversation.messages.where(private: true).last.content).to include('atualizado no contato da Clint')
      expect(st['watch']).to be false
    end

    it 'contato ainda não achado na Clint: tenta de novo e, esgotado, avisa a equipe' do
      stub_request(:post, HOOK).with { |r| r.body.include?('atualizar_email') }
                               .to_return do |req|
                                 bodies << JSON.parse(req.body)
                                 { status: 404, body: { ok: false, motivo: 'contato_nao_encontrado' }.to_json,
                                   headers: { 'Content-Type' => 'application/json' } }
                               end
      msg(:incoming, t0 + 8.minutes, 'carla@exemplo.com')
      at = t0 + 9.minutes
      handoff(at).watch!
      6.times do
        handoff(at).update_email!
        at += 20.minutes
      end
      expect(st['email_update']).to include('status' => 'falhou', 'tries' => 5)
      expect(conversation.messages.where(private: true).last.content).to include('Atualize o e-mail à mão')
    end

    it 'TLS travado: insiste por ~30 min (gravar o e-mail é seguro de repetir) e só então avisa' do
      calls = 0
      stub_request(:post, HOOK).with { |r| r.body.include?('atualizar_email') }.to_return do
        calls += 1
        raise Net::OpenTimeout
      end
      msg(:incoming, t0 + 8.minutes, 'carla@exemplo.com')
      at = t0 + 9.minutes
      handoff(at).watch! # detecta
      (0..31).each { |m| handoff(at + m.minutes).watch! }
      expect(calls).to eq(6)
      expect(st['email_update']).to include('status' => 'falhou', 'tries' => 5)
      expect(conversation.messages.where(private: true).last.content).to include('Atualize o e-mail à mão', '6 tentativas')
    end

    it 'dados inválidos (422): não adianta repetir' do
      stub_request(:post, HOOK).with { |r| r.body.include?('atualizar_email') }
                               .to_return(status: 422, body: { ok: false, motivo: 'dados_invalidos' }.to_json,
                                          headers: { 'Content-Type' => 'application/json' })
      msg(:incoming, t0 + 8.minutes, 'carla@exemplo.com')
      handoff(t0 + 9.minutes).watch!
      handoff(t0 + 9.minutes).watch!
      expect(st['email_update']).to include('status' => 'falhou')
    end
  end

  it 'conta de teste: o lead vai com teste: true e a nota marca [TESTE]' do
    setting.update!(config: setting.config.merge('lead_test_usernames' => ['@Carla.Semijoias']))
    stub_request(:post, HOOK).to_return do |req|
      bodies << JSON.parse(req.body)
      { status: 200, body: { ok: true, teste: true }.to_json, headers: { 'Content-Type' => 'application/json' } }
    end
    handoff(t0).register!(lead_args)
    handoff(t0 + 5.minutes).deliver!('deliver')
    expect(sent_bodies.last).to include('teste' => true)
    expect(st).to include('teste' => true)
    expect(conversation.messages.where(private: true).last.content).to start_with('[TESTE] [IA] Lead enviado')
  end

  # Etapa 11 (10/12/2026): os containers do Swarm às vezes travam no TLS com o n8n. Falha antes de a requisição sair
  # (conexão/TLS) é segura de repetir: insiste por ~30 min (1, 2, 4, 8 e 15 min) e só então avisa a equipe.
  describe 'novas tentativas do envio ao n8n' do
    def deliver_attempts(start)
      at = start
      SocialSelling::LeadHandoff::DELIVERY_RETRIES.each do |wait|
        at += wait
        handoff(at - 10.seconds).watch! # antes da hora: nada
        handoff(at).watch!
      end
      at
    end

    it 'falha na conexão/TLS: tenta 42 vezes em ~3,5 h, sem lead duplicado, e só então avisa (IA segue ligada)' do
      stub_request(:post, HOOK).to_raise(Net::OpenTimeout)
      handoff(t0).register!(lead_args.merge('email' => 'carla@exemplo.com'))
      handoff(t0).deliver!('deliver')
      expect(st).to include('status' => 'enviando', 'last_error' => 'open_timeout', 'attempts' => 1)
      expect(Time.zone.parse(st['retry_at'])).to eq(t0 + 1.minute)
      expect(SocialSelling::LeadHandoff::DELIVERY_RETRIES.first(5).sum).to eq(30.minutes)
      expect(SocialSelling::LeadHandoff::DELIVERY_RETRIES.sum).to eq(210.minutes)

      last = deliver_attempts(t0)
      expect(a_request(:post, HOOK)).to have_been_made.times(42)
      expect(last).to eq(t0 + 210.minutes)
      expect(st).to include('status' => 'erro', 'attempts' => SocialSelling::LeadHandoff::DELIVERY_RETRIES.size + 1)
      expect(conversation.reload.label_list).to be_empty
      note = conversation.messages.where(private: true).last.content
      expect(note).to include('NÃO chegou ao time comercial', '42 tentativas')
      expect(handoff(last + 1.minute).register!('email' => 'x@y.com')).to include(status: 'erro')
    end

    it 'a conexão volta no meio: envia uma vez e para de tentar' do
      calls = 0
      stub_request(:post, HOOK).to_return do |req|
        calls += 1
        raise Net::OpenTimeout if calls < 3

        bodies << JSON.parse(req.body)
        { status: 200, body: { ok: true }.to_json, headers: { 'Content-Type' => 'application/json' } }
      end
      handoff(t0).register!(lead_args.merge('email' => 'carla@exemplo.com'))
      handoff(t0).deliver!('deliver')
      deliver_attempts(t0)
      expect(calls).to eq(3)
      expect(bodies.size).to eq(1)
      expect(st).to include('status' => 'enviado', 'attempts' => 3)
    end

    it 'resposta perdida depois de a requisição sair (ReadTimeout): não repete e pede conferência na Clint' do
      stub_request(:post, HOOK).to_raise(Net::ReadTimeout)
      handoff(t0).register!(lead_args.merge('email' => 'carla@exemplo.com'))
      handoff(t0).deliver!('deliver')
      deliver_attempts(t0)
      expect(a_request(:post, HOOK)).to have_been_made.once
      expect(st).to include('status' => 'erro', 'last_error' => 'read_timeout')
      note = conversation.messages.where(private: true).last.content
      expect(note).to include('pode ter chegado', 'Confira na Clint')
      expect(note).not_to include('NÃO chegou')
    end

    it 'HTTP 500 do n8n (pode ter processado): não repete; 503/429 (recusado antes): repete' do
      stub_request(:post, HOOK).to_return(status: 500, body: '{}')
      handoff(t0).register!(lead_args.merge('email' => 'carla@exemplo.com'))
      handoff(t0).deliver!('deliver')
      expect(st).to include('status' => 'erro', 'last_error' => 'http_500')

      expect(SocialSelling::LeadWebhook.retryable_status?(503)).to be true
      expect(SocialSelling::LeadWebhook.retryable_status?(429)).to be true
      expect(SocialSelling::LeadWebhook.retryable_status?(500)).to be false
      expect(SocialSelling::LeadWebhook.retryable_status?(504)).to be false
    end
  end

  describe SocialSelling::LeadWebhook do
    it 'falha ao abrir a conexão ou no TLS: nada saiu, pode repetir' do
      allow_any_instance_of(Net::HTTP).to receive(:start).and_raise(OpenSSL::SSL::SSLError, 'handshake') # rubocop:disable RSpec/AnyInstance
      r = described_class.new.post(nome: 'x')
      expect(r).to have_attributes(ok: false, retryable: true, uncertain: false, code: 'ssl_error')
      expect(a_request(:post, HOOK)).not_to have_been_made
    end

    it 'conexão caiu depois de a requisição sair: incerto, não repete' do
      stub_request(:post, HOOK).to_raise(Errno::ECONNRESET)
      expect(described_class.new.post(nome: 'x')).to have_attributes(ok: false, retryable: false, uncertain: true)
    end
  end

  it 'sem WhatsApp nem e-mail: não cadastra' do
    expect(handoff(t0).register!('nome' => 'Carla', 'whatsapp' => '123')).to include(ok: false, status: 'sem_contato')
    expect(st).to be_empty
  end

  it 'sem prospect: o card da conversa vai para Ganho' do
    prospect.destroy!
    handoff(t0).register!(lead_args.merge('email' => 'carla@exemplo.com'))
    handoff(t0).deliver!('deliver')
    item = PipelineItem.find_by(conversation_id: conversation.id, pipeline_id: pipeline.id)
    expect(item.pipeline_stage_id).to eq(stages['ganho'].id)
  end

  describe 'POST /public/api/v1/agent_bots/social_lead', type: :request do
    def call(key, body)
      post '/public/api/v1/agent_bots/social_lead', params: body.merge(conversation_id: conversation.id).to_json,
                                                    headers: { 'X-API-Key' => key, 'Content-Type' => 'application/json' }
    end

    it 'recusa chave errada e cadastra com a chave do agente' do
      call('outra', lead_args)
      expect(response).to have_http_status(:unauthorized)
      call('chave-do-agente', lead_args)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('status' => 'aguardando_email')
      expect(st.dig('fields', 'segmento')).to eq('semijoias')
    end
  end
end
