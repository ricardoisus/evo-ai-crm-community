require 'rails_helper'
require 'webmock/rspec'

RSpec.describe SocialSelling::Cycle do
  include ActiveJob::TestHelper

  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:user) { User.create!(name: 'Ricardo', email: "r#{SecureRandom.hex(3)}@ex.com") }
  let(:bot) { AgentBot.create!(name: 'Agente Incon', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x', bot_provider: 'evo_ai', api_key: 'k') }
  let!(:abi) { AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending]) }
  let(:setting) do
    SocialSellingSetting.create!(inbox: box, enabled: true, config: { 'sender_user_id' => user.id, 'opening_interval_min' => [3, 8] })
  end
  let(:cycle) { described_class.new(setting.reload) }
  let(:noon) { Time.zone.parse('2026-12-10 15:00:00 UTC') } # 12:00 em Brasília
  let(:dossier) do
    { 'fonte' => 'descricao_manual', 'classe' => 'inconclusivo', 'decisao' => 'abordar', 'motivo_decisao' => 'Engenheiro, perfil cuidado',
      'gancho' => '', 'sinais' => [], 'genero' => 'masculino' }
  end
  let(:opening) { "Oi, Ricardo!\n\nVi que você chegou por aqui, seja muito bem-vindo!\n\nHoje você trabalha com revendedoras?" }

  def ig_contact(username, name: 'Ricardo Henrique')
    contact = Contact.create!(name: name, additional_attributes: { 'social_instagram_user_name' => username })
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    [contact, ci]
  end

  # Cenários de envio pela API e follow-ups com a pessoa já escrevendo na conversa: desde 10/12/2026 quem já tem
  # mensagens na Evo vira conversa_existente (spec/services/social_selling/existing_conversation_spec.rb); aqui a regra é
  # desligada para continuar testando o envio pela API e a máquina de follow-ups.
  def without_existing_conversation_rule!
    allow(SocialSelling::ExistingConversation).to receive(:source).and_return(nil)
  end

  def incoming(conversation, at, text = 'Olá')
    conversation.messages.create!(inbox: box, message_type: :incoming, content: text, sender: conversation.contact, created_at: at)
  end

  def prospect(attrs = {})
    SocialSellingProspect.create!({ inbox: box, username: 'oricardohenrique_', origin: 'novo_seguidor',
                                    display_name: 'Ricardo Henrique' }.merge(attrs))
  end

  # memória do agente (SessionSyncService): sem isso a suíte falha quando roda junto de outro spec com WebMock
  before { stub_request(:post, %r{http://evo_processor:8000/api/v1/sessions/}).to_return(status: 201, body: '{}') }

  before do
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
    allow_any_instance_of(SocialSelling::Triage).to receive(:call).and_return(dossier)
    allow_any_instance_of(SocialSelling::OpeningWriter).to receive(:call).and_return(opening)
    allow_any_instance_of(SocialSelling::FollowupWriter).to receive(:call)
      .and_return("Retomando por aqui, Ricardo.\n\nHoje você trabalha com revendedoras?")
    travel_to noon
  end

  it 'tria, gera a abertura e envia pela conversa existente dentro da janela de 24 h' do
    without_existing_conversation_rule!
    contact, ci = ig_contact('oricardohenrique_')
    conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
    incoming(conv, noon - 2.hours)
    p = prospect

    res = cycle.step
    expect(res['action']).to eq('abertura')
    p.reload
    expect(p.status).to eq('abordado')
    expect(p.approached_at).to be_present
    expect(p.conversation_id).to eq(conv.id)
    msg = conv.messages.outgoing.last
    expect(msg.content).to eq(opening)
    expect(msg.sender).to eq(user)
    expect(setting.reload.next_send_at).to be > noon + 2.minutes
    expect(setting.counters['openings']).to eq(1)
    expect(p.events.map { |e| e['type'] }).to include('triagem', 'abertura')

    # intervalo: o próximo passo não envia nada
    expect(described_class.new(setting.reload).step['action']).to eq('aguardando_intervalo')
  end

  it 'nunca faz duas aberturas para a mesma pessoa' do
    without_existing_conversation_rule!
    contact, ci = ig_contact('oricardohenrique_')
    conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
    incoming(conv, noon - 1.hour)
    p = prospect(status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
    cycle.open!(p)
    expect(cycle.open!(p.reload)['action']).to eq('ja_abordado')
    expect(conv.messages.outgoing.count).to eq(1)
  end

  it 'abre conversa nova quando o contato existe mas a conversa foi apagada (janela ainda aberta)' do
    contact, = ig_contact('oricardohenrique_')
    p = prospect(status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening, last_incoming_at: noon - 3.hours)
    res = cycle.open!(p)
    expect(res['action']).to eq('abertura')
    conv = Conversation.find(p.reload.conversation_id)
    expect(conv.contact).to eq(contact)
    expect(conv.messages.outgoing.last.content).to eq(opening)
  end

  it 'sem conversa (seguidor que nunca escreveu) vai para envio manual com a mensagem pronta' do
    p = prospect
    cycle.step
    p.reload
    expect(p.status).to eq('abordagem_manual')
    expect(p.opening_message).to eq(opening)
    expect(p.approached_at).to be_nil
  end

  it 'janela de 24 h fechada também vai para envio manual' do
    without_existing_conversation_rule!
    contact, ci = ig_contact('oricardohenrique_')
    conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
    incoming(conv, noon - 30.hours)
    p = prospect(status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
    expect(cycle.open!(p)['action']).to eq('abordagem_manual')
    expect(conv.messages.outgoing.count).to eq(0)
  end

  it 'fora do horário não envia, mas tria' do
    travel_to Time.zone.parse('2026-12-10 01:00:00 UTC') # 22:00 em Brasília
    p = prospect
    expect(cycle.step['action']).to eq('fora_do_horario')
    expect(p.reload.status).to eq('triado')
  end

  it 'respeita a etiqueta ia-desativada' do
    contact, ci = ig_contact('oricardohenrique_')
    conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
    incoming(conv, noon - 1.hour)
    conv.add_labels(['ia-desativada'])
    p = prospect(status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
    cycle.open!(p)
    expect(p.reload.status).to eq('ia_desativada')
    expect(conv.messages.outgoing.count).to eq(0)
  end

  it 'marca resposta e faz follow-up só sem resposta, dentro da janela, até o máximo' do
    without_existing_conversation_rule!
    contact, ci = ig_contact('oricardohenrique_')
    conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
    incoming(conv, noon - 1.hour)
    p = prospect(status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
    cycle.open!(p)

    travel_to noon + 19.hours # 07:00 do dia seguinte em Brasília: ainda fora do horário
    expect(described_class.new(setting.reload).step['action']).to eq('fora_do_horario')

    travel_to noon + 21.hours # 09:00: follow-up vencido, mas a janela (24 h da última mensagem dela) ainda vale
    setting.update_columns(next_send_at: nil)
    res = described_class.new(setting.reload).step
    expect(res['action']).to eq('followup')
    expect(p.reload.followups_sent).to eq(1)
    expect(conv.messages.outgoing.last.content).to start_with('Retomando por aqui, Ricardo.')

    incoming(conv, 1.minute.from_now, 'Trabalho com semijoias')
    travel_to 5.minutes.from_now
    described_class.new(setting.reload).step
    expect(p.reload.status).to eq('respondeu')
  end

  it 'sem janela, o follow-up não sai e o contato fica sem_janela' do
    without_existing_conversation_rule!
    contact, ci = ig_contact('oricardohenrique_')
    conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
    incoming(conv, noon - 20.hours)
    p = prospect(status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
    cycle.open!(p)
    travel_to noon + 20.hours
    setting.update_columns(next_send_at: nil)
    described_class.new(setting.reload).step
    expect(p.reload.status).to eq('sem_janela')
    expect(conv.messages.outgoing.count).to eq(1)
  end

  it 'pausa sozinho depois de 3 erros de envio seguidos' do
    without_existing_conversation_rule!
    3.times do |i|
      contact, ci = ig_contact("pessoa#{i}")
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      incoming(conv, noon - 1.hour)
      p = prospect(username: "pessoa#{i}", status: 'triado', dossier: dossier, decision: 'abordar', opening_message: opening)
      cycle.open!(p)
      Message.find(p.reload.last_message_id).update_columns(status: Message.statuses[:failed])
    end
    described_class.new(setting.reload).step
    expect(setting.reload.paused_reason).to include('3 envios recusados')
    expect(SocialSellingProspect.where(status: 'erro').count).to eq(3)
    expect(described_class.new(setting.reload).step['action']).to eq('pausado')
  end

  it 'perfil fora do público não é abordado' do
    allow_any_instance_of(SocialSelling::Triage).to receive(:call)
      .and_return(dossier.merge('classe' => 'nao_vende', 'decisao' => 'nao_abordar', 'motivo_decisao' => 'agência de marketing'))
    p = prospect
    cycle.step
    expect(p.reload.status).to eq('nao_abordar')
    expect(p.opening_message).to be_nil
  end
end
