require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

# Etapa 9 (10/12/2026): a primeira mensagem de uma conversa sem histórico na Evo espera o histórico do Direct; o agente
# lê esse histórico na própria sessão (eventos no processor) antes de responder.
RSpec.describe 'Social Selling: histórico do Direct antes do agente responder' do
  include ActiveJob::TestHelper

  GW_HI = 'https://ig-gateway.test'.freeze
  PROC_HI = 'http://processor.test'.freeze

  let(:agent_id) { SecureRandom.uuid }
  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:bot) do
    AgentBot.create!(name: 'Incon - Instagram Social Selling', outgoing_url: "http://evo_processor:8000/api/v1/a2a/#{agent_id}",
                     bot_provider: 'evo_ai', api_key: 'bot-key')
  end
  let!(:abi) { AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending]) }
  let!(:setting) { SocialSellingSetting.create!(inbox: box, enabled: true, config: { 'ig_business_id' => '1' }) }
  let(:contact) { Contact.create!(name: 'Thaís', additional_attributes: { 'social_instagram_user_name' => 'thaisoliveira.semijoias' }) }
  let(:conversation) do
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
  end
  let(:listener) { AgentBotListener.instance }
  let(:now) { Time.zone.parse('2026-12-10 16:18:00 UTC') }
  let(:history) do
    { username: 'thaisoliveira.semijoias', thread_key: '104189', count: 5, complete: true, opened: true, messages: [
      { id: 'mid.1', direction: 'saida', kind: 'texto', text: 'Oi Thaís! Vi suas semijoias', sent_at: '2026-12-08T14:00:00.000Z' },
      { id: 'mid.2', direction: 'saida', kind: 'texto', text: 'Você trabalha com revendedoras?', sent_at: '2026-12-08T14:00:10.000Z' },
      { id: 'mid.3', direction: 'entrada', kind: 'audio', text: '[áudio de 12s]', sent_at: '2026-12-09T10:00:00.000Z' },
      { id: 'mid.4', direction: 'saida', kind: 'texto', text: 'Show! Posso te mostrar como funciona?', sent_at: '2026-12-09T10:05:00.000Z' },
      { id: 'mid.5', direction: 'entrada', kind: 'texto', text: 'Pode sim', sent_at: '2026-12-10T16:17:50.000Z' }
    ] }
  end

  def json(body, status = 200)
    { status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  def incoming(text, at: now)
    conversation.messages.create!(inbox: box, message_type: :incoming, content: text, sender: contact, created_at: at)
  end

  def event_for(message)
    Events::Base.new('message.created', Time.zone.now, message: message)
  end

  def stub_history(body = history, status = 200)
    stub_request(:get, %r{#{GW_HI}/threads/thaisoliveira\.semijoias}).to_return(json(body, status))
  end

  let!(:events) { stub_request(:post, %r{#{PROC_HI}/api/v1/sessions/.+/events}).to_return(json({ id: 'e' }, 201)) }

  before do
    Current.reset
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(BotRuntime::Config).to receive(:enabled?).and_return(true)
    allow(listener).to receive(:message_created) # cada teste chama o listener (ou hold?) quando quer
    allow(SocialSelling::Gateway).to receive(:token).and_return('segredo-do-gateway')
    travel_to now
  end

  around do |ex|
    ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: GW_HI, EVO_AI_PROCESSOR_URL: PROC_HI) { ex.run }
  end

  after { WebMock.reset! }

  it 'retém a primeira mensagem, importa o histórico na conversa e na sessão do agente e só então entrega' do
    SocialSellingDirectThread.create!(inbox: box, username: 'thaisoliveira.semijoias', thread_key: '104189', seen_at: now)
    msg = incoming('Pode sim')
    dispatched = []
    allow(listener).to receive(:dispatch_bot_payload) { |_bot, payload| dispatched << payload[:id] }
    allow(listener).to receive(:message_created).and_call_original
    allow(BotRuntime::DelegationService).to receive(:new).and_raise('não deveria entregar agora')
    listener.message_created(event_for(msg))
    expect(SocialSelling::HistoryImportJob).to have_been_enqueued.with(conversation.id)
    expect(conversation.reload.additional_attributes.dig('social_selling_history', 'status')).to eq('pendente')

    # outra mensagem enquanto o histórico é lido também espera
    msg2 = incoming('Me conta', at: now + 5.seconds)
    listener.message_created(event_for(msg2))
    expect(conversation.reload.additional_attributes.dig('social_selling_history', 'held')).to eq([msg.id, msg2.id])

    expect(dispatched).to be_empty
    stub = stub_history
    SocialSelling::HistoryImportJob.perform_now(conversation.id)

    expect(stub.with(query: { limit: '50', thread_key: '104189' })).to have_been_made
    imported = conversation.messages.where("source_id LIKE 'ig_direct:%'").order(:created_at)
    expect(imported.map(&:content)).to eq(['Oi Thaís! Vi suas semijoias', 'Você trabalha com revendedoras?', '[áudio de 12s]',
                                           'Show! Posso te mostrar como funciona?'])
    expect(imported.map(&:message_type)).to eq(%w[outgoing outgoing incoming outgoing])
    expect(imported.all? { |m| m.imported? && m.content_attributes['social_selling_history'] == true }).to be true
    expect(imported.first.created_at).to eq(Time.zone.parse('2026-12-08T14:00:00Z'))
    expect(a_request(:post, %r{#{PROC_HI}/api/v1/sessions/#{conversation.id}_#{agent_id}/events})
             .with(body: hash_including('author' => 'assistant', 'role' => 'model', 'content' => 'Oi Thaís! Vi suas semijoias')))
      .to have_been_made
    expect(events).to have_been_made.times(4)
    expect(dispatched).to eq([msg.id, msg2.id])
    st = conversation.reload.additional_attributes['social_selling_history']
    expect(st).to include('status' => 'importado', 'count' => 4, 'dispatched' => 2)

    # a conversa agora tem histórico: a próxima mensagem vai direto ao agente
    msg3 = incoming('Ok', at: now + 1.minute)
    expect(SocialSelling::HistoryImport.hold?(bot, msg3, 'message_created')).to be false
  end

  it 'conversa que já tem mensagens na Evo não é retida' do
    incoming('Oi', at: now - 1.day)
    msg = incoming('Tudo bem?')
    expect(SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')).to be false
  end

  it 'conversa que só tem o nosso follow-up (eco do navegador) retém a resposta e importa o começo do Direct' do
    conversation.messages.create!(inbox: box, message_type: :outgoing, content: 'Passando para retomar', created_at: now - 1.hour)
    msg = incoming('Pode sim')
    expect(SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')).to be true
    stub_history
    allow(listener).to receive(:dispatch_bot_payload)
    SocialSelling::HistoryImportJob.perform_now(conversation.id)
    expect(conversation.messages.where("source_id LIKE 'ig_direct:%'").count).to eq(4)
    expect(listener).to have_received(:dispatch_bot_payload).once
  end

  it 'conversa que começa pela abertura do Social Selling não é retida (a Evo já tem o começo)' do
    SocialSellingProspect.create!(inbox: box, username: 'thaisoliveira.semijoias', origin: 'novo_seguidor', status: 'abordado',
                                  approached_at: now - 1.hour, opening_message: "Oi, Thaís!\n\nComo vão as vendas?")
    conversation.messages.create!(inbox: box, message_type: :outgoing, content: "Oi, Thaís!\n\nComo vão as  vendas?", created_at: now - 1.hour)
    msg = incoming('Vão bem')
    expect(SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')).to be false

    marked = Conversation.create!(inbox: box, contact: contact, contact_inbox: conversation.contact_inbox, status: :open)
    marked.messages.create!(inbox: box, message_type: :outgoing, content: 'Abertura', created_at: now - 1.hour,
                            content_attributes: { 'social_selling_opening' => true })
    msg2 = marked.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: now)
    expect(SocialSelling::HistoryImport.hold?(bot, msg2, 'message_created')).to be false
  end

  it 'caixa sem Social Selling ou sem o navegador configurado segue como antes' do
    msg = incoming('Oi')
    ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: '') do
      expect(SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')).to be false
    end
    setting.update!(config: setting.config.merge('history_import_enabled' => false))
    expect(SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')).to be false
  end

  it 'navegador ocupado: tenta de novo; esgotadas as tentativas, entrega com a nota de contexto na sessão' do
    msg = incoming('Pode sim')
    SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')
    stub_history({ erro: 'ocupado' }, 409)
    allow(listener).to receive(:dispatch_bot_payload)

    SocialSelling::HistoryImportJob.perform_now(conversation.id)
    expect(SocialSelling::HistoryImportJob).to have_been_enqueued.with(conversation.id, 1)
    expect(listener).not_to have_received(:dispatch_bot_payload)

    SocialSelling::HistoryImportJob.perform_now(conversation.id, 3)
    expect(listener).to have_received(:dispatch_bot_payload).once
    expect(a_request(:post, %r{/events}).with(body: hash_including('author' => 'user', 'content' => SocialSelling::HistoryImport::FALLBACK_NOTE)))
      .to have_been_made
    expect(conversation.reload.additional_attributes['social_selling_history']).to include('status' => 'sem_historico', 'reason' => 'ocupado')
    expect(conversation.messages.where(content: SocialSelling::HistoryImport::FALLBACK_NOTE)).to be_empty # nota só na sessão
  end

  it 'sem conversa no Direct: entrega normalmente, sem nota' do
    msg = incoming('Oi')
    SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')
    stub_history({ erro: 'conversa_nao_encontrada' }, 404)
    allow(listener).to receive(:dispatch_bot_payload)
    SocialSelling::HistoryImportJob.perform_now(conversation.id)
    expect(listener).to have_received(:dispatch_bot_payload).once
    expect(events).not_to have_been_made
    expect(conversation.reload.additional_attributes.dig('social_selling_history', 'status')).to eq('sem_conversa_no_direct')
  end

  it 'IA desligada enquanto o histórico era lido: importa, mas não entrega ao agente' do
    msg = incoming('Pode sim')
    SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')
    stub_history
    AgentBots::ConversationAiSwitch.new(conversation).pause!(nil)
    allow(listener).to receive(:dispatch_bot_payload)
    SocialSelling::HistoryImportJob.perform_now(conversation.id)
    expect(listener).not_to have_received(:dispatch_bot_payload)
  end

  it 'retenção esquecida expira e a mensagem segue' do
    msg = incoming('Oi')
    SocialSelling::HistoryImport.hold?(bot, msg, 'message_created')
    travel_to now + 11.minutes
    msg2 = incoming('Alô', at: Time.current)
    expect(SocialSelling::HistoryImport.hold?(bot, msg2, 'message_created')).to be false
    expect(conversation.reload.additional_attributes.dig('social_selling_history', 'status')).to eq('expirado')
  end

  it 'importação manual (conversa que o agente já respondeu) não duplica o que a Evo já tem' do
    incoming('Pode sim', at: Time.zone.parse('2026-12-10T16:18:00Z'))
    conversation.messages.create!(inbox: box, message_type: :outgoing, content: 'Olá! Que bom te ver', sender: bot,
                                  created_at: Time.zone.parse('2026-12-10T16:18:30Z'))
    n = SocialSelling::HistoryImport.import!(conversation, history.deep_stringify_keys)
    expect(n).to eq(4)
    expect(SocialSelling::HistoryImport.import!(conversation.reload, history.deep_stringify_keys)).to eq(0)
  end

  describe AgentBots::SessionSyncService do
    it 'leva a transcrição do áudio (ou um marcador) para a sessão do agente' do
      msg = incoming(nil)
      attachment = msg.attachments.new(file_type: :audio, extension: 'mp4', meta: { 'transcribed_text' => 'Quero saber o preço' })
      attachment.file.attach(io: StringIO.new('a'), filename: 'a.mp4', content_type: 'audio/mp4')
      attachment.save!
      described_class.new(conversation).add_message_event(msg.reload)
      expect(a_request(:post, %r{/events}).with(body: hash_including('content' => '[Áudio transcrito] Quero saber o preço'))).to have_been_made

      attachment.update!(meta: {})
      described_class.new(conversation).add_message_event(msg.reload)
      expect(a_request(:post, %r{/events}).with(body: hash_including('content' => '[áudio sem transcrição]'))).to have_been_made
    end

    it 'sem EVO_AI_PROCESSOR_URL, usa o processor do próprio agente (origem do outgoing_url)' do
      stub = stub_request(:post, %r{\Ahttp://evo_processor:8000/api/v1/sessions/.+/events}).to_return(json({ id: 'e' }, 201))
      msg = incoming('Oi')
      ClimateControl.modify(EVO_AI_PROCESSOR_URL: nil) { described_class.new(conversation).add_message_event(msg) }
      expect(stub).to have_been_made
    end
  end
end
