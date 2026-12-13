require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

# Modo diagnóstico pelo Direct (comentário "venda/vendas", Incon, 10/12/2026): marcação do agente -> botões e imagens,
# lead no formato do Form2026_017 com origem própria e lembrete único após 2 h.
RSpec.describe SocialSelling::Diagnostic do
  include ActiveJob::TestHelper

  DG_IG_ID = '17841412488365232'.freeze
  DG_HOOK_URL = 'https://n8n.test/webhook/lead-diag'.freeze

  let(:channel) do
    stub_request(:post, %r{graph\.instagram\.com/v23\.0/\d+/subscribed_apps}).to_return(status: 200, body: '{"success":true}')
    Channel::Instagram.create!(instagram_id: DG_IG_ID, access_token: 'tok-teste', expires_at: 30.days.from_now)
  end
  let(:box) { Inbox.create!(name: 'inconvendas', channel: channel, enable_auto_assignment: false) }
  let(:bot) do
    AgentBot.create!(name: 'Incon - Instagram', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x', bot_provider: 'evo_ai',
                     api_key: 'chave')
  end
  let!(:abi) { AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending]) }
  let!(:setting) { SocialSellingSetting.create!(inbox: box, enabled: true, config: { 'comment_trigger_enabled' => true }) }
  let(:contact) { Contact.create!(name: 'Ana', additional_attributes: { 'social_instagram_user_name' => 'ana.souza' }) }
  let(:conversation) do
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: '555')
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
  end
  let(:event) do
    SocialSellingCommentEvent.create!(inbox: box, comment_id: '1801', igsid: '555', username: 'ana.souza', media_id: '1802',
                                      ad_id: '120', text: 'Vendas', status: 'iniciado')
  end

  before do
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
    stub_request(:post, /evo_processor/).to_return(status: 201, body: '{}')
  end

  describe 'segmento digitado de joias ou semijoias' do
    let(:fields) do
      { 'nome' => 'Debora', 'whatsapp' => '41999999999', 'marca' => 'Outro segmento', 'outro_segmento' => 'Outro',
        'segmento_texto' => 'Jóias e semi jóias', 'posicao' => 'Representante', 'consignacao' => 'Sim, já trabalho',
        'estoque' => 'Acima de R$100 mil' }
    end

    it 'trata como marca de semijoias, sem perguntar segmento' do
      answers = described_class.answers(fields)
      expect(answers['Você possui uma marca de semijoias ou trabalha em outro segmento?']).to eq('Tenho uma marca de semijoias')
      expect(answers.keys).not_to include('Qual é o segmento da sua empresa?', 'Qual é o principal segmento da sua empresa?')
      expect(described_class.missing_fields(fields)).to be_empty
    end

    it 'mantém outro segmento quando o texto não fala de joias' do
      other = fields.merge('segmento_texto' => 'Papelaria')
      answers = described_class.answers(other)
      expect(answers['Você possui uma marca de semijoias ou trabalha em outro segmento?']).to eq('Trabalho em outro segmento')
      expect(answers['Qual é o segmento da sua empresa?']).to eq('Papelaria')
    end
  end

  describe '.parse' do
    it 'tira a marcação do texto e devolve botões (até 20 caracteres) e imagens' do
      out = described_class.parse("Ana, você tem uma marca de semijoias ou trabalha em outro segmento?\n" \
                                  "[opções: Marca de semijoias | Outro segmento | Um rótulo comprido demais aqui]\n[imagem: apresentacao]\n[imagem: nao_existe]")
      expect(out[:text]).to eq('Ana, você tem uma marca de semijoias ou trabalha em outro segmento?')
      expect(out[:quick_replies]).to eq(['Marca de semijoias', 'Outro segmento', 'Um rótulo comprido d'])
      expect(out[:quick_replies]).to all(satisfy { |l| l.length <= 20 })
      expect(out[:images]).to eq(['apresentacao'])
    end

    it 'limita quantidade de botões e tamanho no payload' do
      labels = (1..16).map { |n| "#{n} #{'a' * 22}" }
      parsed = described_class.parse("Pergunta?\n[opções: #{labels.join(' | ')}]")
      expect(parsed[:quick_replies].size).to eq(13)
      expect(described_class.quick_replies_param(labels).map { |button| button[:title].size }).to eq([20] * 13)
    end

    it 'aceita "opcoes" sem acento e ignora texto sem marcação' do
      expect(described_class.parse("Pergunta?\n[opcoes: Sim, já trabalho | Quero começar]")[:quick_replies])
        .to eq(['Sim, já trabalho', 'Quero começar'])
      expect(described_class.markup?('Oi, tudo bem?')).to be false
    end
  end

  describe 'mensagem do agente' do
    it 'preserva texto com marcação fora do diagnóstico' do
      text = "Pergunta?\n[opções: Sim | Não]"
      msg = AgentBots::MessageCreator.new(bot).create_bot_reply(text, conversation)
      expect(msg.content).to eq(text)
      expect(msg.content_attributes['quick_replies']).to be_nil
    end

    it 'vira mensagem com botões de resposta rápida e imagem anexada; o Instagram recebe quick_replies' do
      described_class.start!(conversation, event)
      msg = AgentBots::MessageCreator.new(bot).create_bot_reply(
        "A Incon é especializada em trazer novas revendedoras.\n[imagem: apresentacao]", conversation
      )
      expect(msg.content).to eq('A Incon é especializada em trazer novas revendedoras.')
      expect(msg.attachments.size).to eq(1)
      expect(msg.attachments.first.file.filename.to_s).to eq('apresentacao.jpg')

      q = AgentBots::MessageCreator.new(bot).create_bot_reply("E qual é a sua posição na marca?\n" \
                                                              '[opções: Dono(a) ou sócio(a) | Franqueado(a) | Representante | Não tenho marca]',
                                                              conversation)
      expect(q.content).to eq('E qual é a sua posição na marca?')
      expect(q.content_attributes['quick_replies']).to eq(['Dono(a) ou sócio(a)', 'Franqueado(a)', 'Representante', 'Não tenho marca'])

      bodies = []
      stub_request(:post, %r{graph\.instagram\.com/.*/messages}).to_return do |req|
        bodies << JSON.parse(req.body)
        { status: 200, body: { message_id: 'm1' }.to_json, headers: { 'Content-Type' => 'application/json' } }
      end
      Instagram::SendOnInstagramService.new(message: q).perform
      sent = bodies.last['message']
      expect(sent['text']).to eq('E qual é a sua posição na marca?')
      expect(sent['quick_replies'].map { |r| r['title'] }).to eq(['Dono(a) ou sócio(a)', 'Franqueado(a)', 'Representante', 'Não tenho marca'])
      expect(sent['quick_replies'].first['content_type']).to eq('text')
    end
  end

  describe 'lead (enviar_lead)' do
    let(:bodies) { [] }

    before do
      stub_const('ENV', ENV.to_h.merge('SOCIAL_SELLING_LEAD_WEBHOOK_URL' => DG_HOOK_URL, 'SOCIAL_SELLING_LEAD_WEBHOOK_TOKEN' => 'tok'))
      stub_request(:post, DG_HOOK_URL).to_return do |req|
        bodies << JSON.parse(req.body)
        { status: 200, body: { ok: true }.to_json, headers: { 'Content-Type' => 'application/json' } }
      end
    end

    it 'manda origem Form2026_021, form_name e as respostas com os valores do Form2026_017' do
      described_class.start!(conversation, event)
      handoff = SocialSelling::LeadHandoff.new(conversation.reload, bot)
      handoff.register!('nome' => 'Ana Souza', 'whatsapp' => '(11) 98765-4321', 'email' => 'ana@ex.com',
                        'marca' => 'Marca de semijoias', 'posicao' => 'Dono(a) ou sócio(a)', 'consignacao' => 'Quero começar',
                        'estoque' => 'R$30 a 50 mil', 'nota' => 'Marca/empresa: Ana Joias')
      perform_enqueued_jobs(only: SocialSelling::LeadJob)
      body = bodies.last
      expect(body).to include('origem' => 'Form2026_021--Comentario_Vendas_Instagram',
                              'form_name' => '[Comentário Instagram] | Form2026_017 | SEMI Pontuação',
                              'segmento' => 'Semijoias', 'instagram' => '@ana.souza')
      expect(body['respostas']).to include(
        'Qual o seu nome?' => 'Ana Souza',
        'E qual o seu WhatsApp com DDD?' => '(11) 98765-4321',
        'O seu melhor e-mail?' => 'ana@ex.com',
        'Você possui uma marca de semijoias ou trabalha em outro segmento?' => 'Tenho uma marca de semijoias',
        'Qual é a sua posição na marca?' => 'Sou dono(a) ou sócio(a) da marca',
        'Você trabalha com revendedoras em consignação?' => 'Não, mas quero começar agora nesse modelo',
        'Qual valor de venda total que você tem em estoque?' => 'Tenho de R$30.001 a R$50 mil em estoque para venda'
      )
      expect(body['comentario']).to include('texto' => 'Vendas', 'publicacao_id' => '1802', 'anuncio_id' => '120')
      expect(body['nota']).to start_with('Origem: Comentário "Vendas" no Instagram (@ana.souza)')
    end

    it 'bloqueia envio sem WhatsApp e respostas canônicas, mesmo com e-mail' do
      described_class.start!(conversation, event)
      handoff = SocialSelling::LeadHandoff.new(conversation, bot)
      result = handoff.register!('email' => 'ana@ex.com', 'marca' => 'Marca de semijoias', 'posicao' => 'inventado')
      expect(result).to include(ok: false, status: 'diagnostico_incompleto')
      expect(result[:campos]).to contain_exactly('nome', 'whatsapp', 'posicao', 'consignacao', 'estoque')
      expect(SocialSelling::LeadHandoff.state(conversation.reload)).to be_empty
      expect(bodies).to be_empty
    end

    it 'usa o perfil do comentário para ativar teste mesmo sem username no contato' do
      described_class.start!(conversation, event)
      contact.update!(additional_attributes: {})
      setting.update!(config: setting.config.merge('lead_test_usernames' => ['ana.souza']))
      SocialSelling::LeadHandoff.new(conversation.reload, bot)
                                .register!('nome' => 'Ana', 'whatsapp' => '11987654321', 'email' => 'ana@ex.com',
                                           'marca' => 'Marca de semijoias', 'posicao' => 'Dono(a) ou sócio(a)',
                                           'consignacao' => 'Quero começar', 'estoque' => 'Até R$15 mil')
      perform_enqueued_jobs(only: SocialSelling::LeadJob)
      expect(bodies.last).to include('teste' => true, 'instagram' => '@ana.souza')
    end

    it 'lingerie: segmento e capacidade de captação no lugar do estoque' do
      described_class.start!(conversation, event)
      SocialSelling::LeadHandoff.new(conversation.reload, bot)
                                .register!('nome' => 'Bia', 'whatsapp' => '11987654321', 'email' => 'b@ex.com',
                                           'marca' => 'Outro segmento', 'outro_segmento' => 'Lingerie',
                                           'posicao' => 'Franqueado(a)', 'consignacao' => 'Sim, já trabalho',
                                           'capacidade' => '20 a 50 por mês')
      perform_enqueued_jobs(only: SocialSelling::LeadJob)
      body = bodies.last
      expect(body['segmento']).to eq('Lingerie / moda íntima')
      expect(body['respostas']).to include('Qual é o principal segmento da sua empresa?' => 'Lingerie / moda íntima',
                                           'Hoje sua empresa possui estoque para captar quantos consultores por mês?' =>
                                             'Entre 20 a 50 consultores novos por mês')
    end

    it 'conversa do Social Selling (sem comentário) continua com o formato de antes' do
      SocialSelling::LeadHandoff.new(conversation, bot).register!('nome' => 'Ana', 'whatsapp' => '11987654321', 'email' => 'a@ex.com')
      perform_enqueued_jobs(only: SocialSelling::LeadJob)
      expect(bodies.last.keys).not_to include('origem', 'respostas')
      expect(bodies.last['nota']).to start_with('Origem: Instagram Social Selling')
    end
  end

  describe 'lembrete' do
    before do
      described_class.start!(conversation, event)
      conversation.messages.create!(inbox: box, message_type: :incoming, content: 'Liberar diagnóstico', created_at: 3.hours.ago)
    end

    let!(:ours) do
      conversation.messages.create!(inbox: box, message_type: :outgoing, sender: bot, content: 'E qual é a sua posição?',
                                    created_at: 2.hours.ago - 1.minute)
    end

    it 'agenda após a resposta do agente e manda uma vez só' do
      described_class.after_bot_reply(conversation.reload)
      job = enqueued_jobs.find { |j| j['job_class'] == 'SocialSelling::DiagnosticReminderJob' }
      expect(job).to be_present
      expect(Time.zone.parse(job['scheduled_at'].to_s).to_f).to be_within(60).of(2.hours.from_now.to_f)

      expect(described_class.remind!(conversation.reload, ours.id)).to eq(:enviado)
      expect(conversation.messages.where(message_type: :outgoing).last.content).to eq('Ficou faltando pouco para liberar seu diagnóstico 🙂')
      expect(described_class.remind!(conversation.reload, ours.id)).to eq(:ja_lembrado)
      described_class.after_bot_reply(conversation.reload)
      expect(enqueued_jobs.count { |j| j['job_class'] == 'SocialSelling::DiagnosticReminderJob' }).to eq(1)
    end

    it 'não lembra quem respondeu, quem já virou lead ou fora da janela de 24 h' do
      conversation.messages.create!(inbox: box, message_type: :incoming, content: 'Dono(a) ou sócio(a)')
      expect(described_class.remind!(conversation.reload, ours.id)).to eq(:respondeu)

      other = Conversation.create!(inbox: box, contact: contact, contact_inbox: conversation.contact_inbox, status: :open)
      described_class.start!(other, event)
      other.update!(additional_attributes: other.additional_attributes.merge('social_lead' => { 'status' => 'aguardando_email' }))
      expect(described_class.remind!(other.reload, ours.id)).to eq(:lead)

      late = Conversation.create!(inbox: box, contact: contact, contact_inbox: conversation.contact_inbox, status: :open)
      described_class.start!(late, event)
      late.messages.create!(inbox: box, message_type: :incoming, content: 'oi', created_at: 30.hours.ago)
      anchor = late.messages.create!(inbox: box, message_type: :outgoing, content: 'pergunta', created_at: 29.hours.ago)
      expect(described_class.remind!(late.reload, anchor.id)).to eq(:fora_da_janela)
    end
  end
end
