require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true) # mesmo padrão de spec/requests/internal/vetorial_agent_spec.rb

# Follow-up pelo navegador do homelab (11/12/2026): aberturas pelo navegador vão a quem nunca escreveu, sem janela
# da API; o follow-up lê a conversa do Direct e envia pelo gateway (stubado com WebMock).
RSpec.describe 'Social Selling: follow-up pelo navegador do homelab' do
  include ActiveJob::TestHelper

  GW = 'https://ig-gateway.test'.freeze unless defined?(GW)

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

  let(:followup) { "Retomando por aqui, Ricardo.\n\nHoje você trabalha com revendedoras?" }

  def opened(attrs = {})
    queued({ status: 'abordado', approached_at: noon - 19.hours, last_outgoing_at: noon - 19.hours,
             opening_channel: 'navegador' }.merge(attrs))
  end

  def thread_reply(*msgs)
    { username: 'ana.semijoias', thread_key: '1041', count: msgs.size, complete: true, opened: true,
      messages: msgs.map.with_index { |(dir, text, at), i| { id: "mid.#{i}", direction: dir, kind: 'texto', text: text, sent_at: at.utc.iso8601 } } }
  end

  def stub_thread(*msgs, status: 200)
    stub_request(:get, %r{#{GW}/threads/ana\.semijoias}).to_return(json(status == 200 ? thread_reply(*msgs) : { erro: 'x' }, status))
  end

  def step
    SocialSelling::Cycle.new(setting.reload).step
  end

  it 'envia o follow-up pelo navegador a quem foi aberto pelo navegador (sem conversa na Evo, sem janela)' do
    p = opened
    stub_thread(['saida', opening, noon - 19.hours])
    send = stub_send(thread_id: '3402')

    res = step
    expect(res['action']).to eq('followup')
    expect(send.with { |r| JSON.parse(r.body)['idempotency_key'] == "#{p.id}:followup1:0" && JSON.parse(r.body)['text'] == followup })
      .to have_been_requested.once
    p.reload
    expect(p).to have_attributes(status: 'abordado', followups_sent: 1, browser_thread_id: '3402')
    expect(p.last_outgoing_at).to be_within(1.second).of(noon)
    expect(setting.reload.counters).to include('followups' => 1, 'browser_followups' => 1, 'browser_openings' => 0)
    expect(setting.next_send_at).to be_future
  end

  it 'o histórico do Direct é o contexto do FollowupWriter' do
    p = opened
    stub_thread(['saida', 'Oi, Ana!', noon - 19.hours])
    stub_send
    expect_any_instance_of(SocialSelling::FollowupWriter).to receive(:call)
      .with(p, 1, history: a_string_including('Incon: Oi, Ana!')).and_return(followup)
    step
  end

  it 'antes do prazo nada é lido nem enviado' do
    opened(last_outgoing_at: noon - 2.hours)
    expect(step['action']).not_to eq('followup')
    expect(a_request(:get, %r{#{GW}/threads/})).not_to have_been_made
  end

  it 'se a conversa no Direct termina com mensagem da pessoa, nada sai e ela passa a respondeu' do
    p = opened
    stub_thread(['saida', opening, noon - 19.hours], ['entrada', 'Oi! Trabalho sim', noon - 1.hour])
    send = stub_send

    expect(step['action']).to eq('respondeu')
    expect(send).not_to have_been_requested
    expect(p.reload).to have_attributes(status: 'respondeu', followups_sent: 0)
    expect(p.last_incoming_at).to be_within(1.second).of(noon - 1.hour)
  end

  it 'navegador ocupado: nada muda e tenta no próximo passo' do
    p = opened
    stub_request(:get, %r{#{GW}/threads/}).to_return(json({ erro: 'ocupado' }, 409))
    expect(step['action']).to eq('navegador_ocupado')
    expect(p.reload).to have_attributes(status: 'abordado', followups_sent: 0)
    expect(setting.reload.counters['consecutive_errors']).to eq(0)
  end

  it 'envio sem resposta do gateway conta como enviado (nunca arrisca mensagem dupla) e pede conferência' do
    p = opened
    stub_thread(['saida', opening, noon - 19.hours])
    stub_request(:post, "#{GW}/messages").to_raise(Net::ReadTimeout)
    expect(step['action']).to eq('followup')
    p.reload
    expect(p.followups_sent).to eq(1)
    expect(p.events.map { |e| e['type'] }).to include('envio_incerto')
  end

  it 'não enviado: conta a falha e a próxima tentativa usa outra chave' do
    p = opened
    stub_thread(['saida', opening, noon - 19.hours])
    stub_request(:post, "#{GW}/messages").to_return(json({ status: 'nao_enviado', motivo: 'campo_ausente' }))
      .then.to_return(json({ status: 'enviado' }))
    step
    expect(p.reload).to have_attributes(followups_sent: 0, error_code: 'navegador_campo_ausente')
    setting.update_columns(next_send_at: nil)
    step
    expect(p.reload.followups_sent).to eq(1)
    keys = []
    expect(a_request(:post, "#{GW}/messages").with { |r| keys << JSON.parse(r.body)['idempotency_key'] }).to have_been_made.twice
    expect(keys).to eq(["#{p.id}:followup1:0", "#{p.id}:followup1:1"])
  end

  it 'sessão bloqueada pausa o navegador e nada sai' do
    p = opened
    stub_request(:get, %r{#{GW}/threads/}).to_return(json({ erro: 'sessao_bloqueada', motivo: 'checkpoint' }, 423))
    expect(step['action']).to eq('navegador_bloqueado')
    expect(setting.reload.browser_paused?).to be(true)
    expect(p.reload.followups_sent).to eq(0)
  end

  it 'conta na lista de exclusão não recebe follow-up' do
    opened
    setting.update!(config: setting.config.merge('exclude_usernames' => ['ana.semijoias']))
    step
    expect(a_request(:get, %r{#{GW}/threads/})).not_to have_been_made
  end

  it 'depois do último follow-up espera o prazo antes de marcar perdido' do
    p = opened(followups_sent: 3, last_outgoing_at: noon - 2.hours)
    step
    expect(p.reload.status).to eq('abordado')
    travel_to noon + 1.day
    setting.update_columns(next_send_at: nil)
    step
    expect(p.reload.status).to eq('perdido')
  end

  it 'sem navegador configurado, quem não tem janela fica sem_janela' do
    p = opened
    ClimateControl.modify(SOCIAL_SELLING_GATEWAY_URL: nil) { step }
    expect(p.reload.status).to eq('sem_janela')
  end

  it 'follow-up que descreve o perfil é recusado (mesma regra da abertura)' do
    t = "Retomando por aqui.\n\nVi que a loja tem um catálogo bem claro no perfil. Hoje vocês trabalham com revendedoras?"
    expect(SocialSelling::FollowupWriter.invalid_reason(t, number: 1)).to eq('descreve_o_perfil')
    ok = "Retomando por aqui.\n\nHoje vocês trabalham com revendedoras?"
    expect(SocialSelling::FollowupWriter.invalid_reason(ok, number: 1)).to be_nil
  end
end
