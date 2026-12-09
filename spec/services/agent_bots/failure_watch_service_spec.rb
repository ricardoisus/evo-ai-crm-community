require 'rails_helper'

RSpec.describe AgentBots::FailureWatchService do
  include ActiveJob::TestHelper

  let(:box) { Inbox.create!(name: 'Canal com IA', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:user) { User.create!(name: 'Ricardo', email: "r#{SecureRandom.hex(3)}@ex.com") }
  let(:config) { { 'enabled' => true, 'notify_user_ids' => [user.id.to_s] } }
  let(:bot) do
    AgentBot.create!(name: 'Agente Incon', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x', bot_provider: 'evo_ai',
                     api_key: 'k', bot_config: { 'failure_watch' => config })
  end
  let!(:abi) { AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending]) }
  let(:contact) { Contact.create!(name: 'Lead sintético') }
  let(:conversation) do
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
  end
  let(:t0) { Time.zone.parse('2026-12-09 21:00:00') }
  let(:listener) { AgentBotListener.instance }

  before do
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(listener).to receive(:dispatch_bot_payload)
    allow(listener).to receive(:message_created)
    allow(listener).to receive(:message_updated)
  end

  def msg(type, at, content: 'Eu trabalho com semijoias', status: :sent, private: false, attrs: {})
    conversation.messages.create!(inbox: box, message_type: type, content: content, status: status, private: private,
                                  sender: type == :incoming ? contact : bot, created_at: at, content_attributes: attrs)
  end

  def run(at)
    described_class.new(conversation: conversation.reload, agent_bot: bot.reload, now: at).perform
  end

  def phases
    conversation.reload.additional_attributes['failure_watch']['events'].values.map { |e| [e['type'], e['phase'], e['code']] }
  end

  def notes
    conversation.messages.where(private: true)
  end

  describe 'agente mudo' do
    it 'não age antes de 5 min nem depois de 23 h' do
      msg(:incoming, t0)
      expect(run(t0 + 4.minutes)).to be_nil
      expect(run(t0 + 24.hours)).to be_nil
      expect(listener).not_to have_received(:dispatch_bot_payload)
    end

    it 'entrega de novo ao agente uma vez, juntando as mensagens pendentes' do
      msg(:outgoing, t0 - 1.hour)
      msg(:incoming, t0 - 1.minute, content: 'Oi')
      msg(:incoming, t0)
      expect(run(t0 + 6.minutes)).to eq('tentado_mudo')
      expect(listener).to have_received(:dispatch_bot_payload).once.with(bot,
                                                                         hash_including(event: 'message_created',
                                                                                        content: "Oi\nEu trabalho com semijoias"))
      expect(run(t0 + 7.minutes)).to be_nil # cedo para julgar; sem nova tentativa
      expect(listener).to have_received(:dispatch_bot_payload).once
    end

    it 'agente só estava lento: resolve sem desativar' do
      msg(:incoming, t0)
      run(t0 + 6.minutes)
      msg(:outgoing, t0 + 7.minutes, content: 'Que bom!')
      expect(run(t0 + 11.minutes)).to eq('resolvido')
      expect(conversation.reload.label_list).to be_empty
      expect(notes).to be_empty
    end

    it 'continua mudo: desativa uma vez (etiqueta, canal ignora, nota, aviso) e nunca mais tenta' do
      msg(:incoming, t0)
      run(t0 + 6.minutes)
      expect(run(t0 + 11.minutes)).to eq('desativado')
      label = Label.find_by(title: 'ia-desativada')
      expect(conversation.reload.label_list).to eq(['ia-desativada'])
      expect(abi.reload.ignored_label_ids.map(&:to_s)).to include(label.id.to_s)
      expect(abi.should_process_conversation?(conversation)).to be false
      expect(notes.count).to eq(1)
      expect(notes.first.content).to include('agente_sem_resposta', 'remova a etiqueta ia-desativada')
      expect(user.notifications.count).to eq(1)
      expect(phases).to eq([%w[mudo desativado agente_sem_resposta]])

      5.times { |i| run(t0 + (12 + i).minutes) }
      expect(listener).to have_received(:dispatch_bot_payload).once
      expect(notes.count).to eq(1)
      expect(user.notifications.count).to eq(1)
    end

    it 'resposta do agente recusada pela Meta: desativa com o código' do
      msg(:incoming, t0)
      run(t0 + 6.minutes)
      msg(:outgoing, t0 + 7.minutes, status: :failed, attrs: { 'external_error' => '(#10) 2534022 fora da janela' })
      run(t0 + 11.minutes)
      expect(phases).to eq([%w[mudo desativado meta_10]])
    end

    it 'mensagem vazia (áudio sem transcrição): desativa direto, sem chamar o agente' do
      msg(:incoming, t0, content: nil)
      expect(run(t0 + 6.minutes)).to eq('desativado')
      expect(listener).not_to have_received(:dispatch_bot_payload)
      expect(phases).to eq([%w[mudo desativado mensagem_vazia]])
    end

    it 'humano assume (etiqueta) durante a tentativa: encerra sem aviso' do
      msg(:incoming, t0)
      run(t0 + 6.minutes)
      conversation.add_labels(['ia-desativada'])
      expect(run(t0 + 11.minutes)).to be_nil
      expect(phases).to eq([%w[mudo ignorado sem_resposta]])
      expect(user.notifications.count).to eq(0)
    end

    it 'reativar (remover a etiqueta) não reabre o evento antigo; mensagem nova volta a ser vigiada' do
      msg(:incoming, t0)
      run(t0 + 6.minutes)
      run(t0 + 11.minutes)
      conversation.reload.update_labels([])
      expect(run(t0 + 20.minutes)).to be_nil
      msg(:incoming, t0 + 21.minutes)
      expect(run(t0 + 27.minutes)).to eq('tentado_mudo')
    end

    it 'respeita since, conversa resolvida e contato bloqueado' do
      bot.update!(bot_config: { 'failure_watch' => config.merge('since' => (t0 + 1.minute).iso8601) })
      msg(:incoming, t0)
      expect(run(t0 + 6.minutes)).to be_nil
      bot.update!(bot_config: { 'failure_watch' => config })
      conversation.update!(status: :resolved)
      expect(run(t0 + 6.minutes)).to be_nil
      conversation.update!(status: :open)
      contact.update!(blocked: true)
      expect(run(t0 + 6.minutes)).to be_nil
    end
  end

  describe 'envio recusado' do
    it 'reenvia a mesma mensagem uma vez; aceito -> resolvido' do
      m = msg(:outgoing, t0, status: :failed, attrs: { 'external_error' => '551 user unavailable' })
      allow(SendReplyJob).to receive(:perform_now)
      expect(run(t0 + 1.minute)).to eq('tentado_falha')
      expect(SendReplyJob).to have_received(:perform_now).once.with(m.id)
      expect(run(t0 + 6.minutes)).to eq('resolvido')
      expect(phases).to eq([%w[falha resolvido meta_551]])
    end

    it 'recusado de novo: desativa com o código e não reenvia mais' do
      m = msg(:outgoing, t0, status: :failed, attrs: { 'external_error' => '551 user unavailable' })
      allow(SendReplyJob).to receive(:perform_now) do
        m.reload.update!(status: :failed, content_attributes: { 'external_error' => '551 user unavailable' })
      end
      expect(run(t0 + 1.minute)).to eq('desativado')
      expect(phases).to eq([%w[falha desativado meta_551]])
      3.times { |i| run(t0 + (2 + i).minutes) }
      expect(SendReplyJob).to have_received(:perform_now).once
      expect(user.notifications.count).to eq(1)
    end

    it 'não reenvia falha antiga (> 2 h)' do
      msg(:outgoing, t0, status: :failed)
      allow(SendReplyJob).to receive(:perform_now)
      expect(run(t0 + 3.hours)).to be_nil
      expect(SendReplyJob).not_to have_received(:perform_now)
    end
  end

  describe AgentBots::FailureWatchSchedulerJob do
    it 'só roda para agentes com failure_watch ligado' do
      msg(:incoming, 10.minutes.ago)
      conversation.update_column(:last_activity_at, 10.minutes.ago)
      other = AgentBot.create!(name: 'Sem vigia', outgoing_url: 'http://x.invalid', bot_provider: 'webhook')
      described_class.new.perform
      expect(listener).to have_received(:dispatch_bot_payload).once
      expect(other.bot_config.to_h['failure_watch']).to be_nil
    end

    it 'não roda quando o vigia está desligado no vínculo e no bot' do
      bot.update_column(:bot_config, {})
      msg(:incoming, 10.minutes.ago)
      conversation.update_column(:last_activity_at, 10.minutes.ago)
      described_class.new.perform
      expect(listener).not_to have_received(:dispatch_bot_payload)
    end
  end

  describe 'configuração no vínculo canal↔agente' do
    # O evo-ai-core-service reescreve agent_bots.bot_config inteiro a cada edição do agente (09/12/2026).
    before do
      abi.update!(failure_watch: config.merge('silence_minutes' => 10))
      bot.update_column(:bot_config, { 'send_as_reply' => false })
    end

    it 'o vigia continua ligado depois que o core apaga o bot_config, e usa a config do vínculo' do
      msg(:incoming, t0)
      expect(run(t0 + 6.minutes)).to be_nil # silêncio de 10 min vem do vínculo
      expect(run(t0 + 11.minutes)).to eq('tentado_mudo')
    end

    it 'o agendador encontra o canal pelo vínculo' do
      msg(:incoming, 15.minutes.ago)
      conversation.update_column(:last_activity_at, 15.minutes.ago)
      AgentBots::FailureWatchSchedulerJob.new.perform
      expect(listener).to have_received(:dispatch_bot_payload).once
    end

    it 'o vínculo prevalece sobre o bot_config' do
      abi.update!(failure_watch: { 'enabled' => false })
      bot.update_column(:bot_config, { 'failure_watch' => config })
      msg(:incoming, 15.minutes.ago)
      conversation.update_column(:last_activity_at, 15.minutes.ago)
      AgentBots::FailureWatchSchedulerJob.new.perform
      expect(listener).not_to have_received(:dispatch_bot_payload)
    end
  end
end

RSpec.describe Public::Api::V1::AgentBotActionsController, type: :request do
  let(:box) { Inbox.create!(name: 'Canal com IA', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:pipeline) do
    Pipeline.create!(name: 'IG', pipeline_type: 'sales', created_by: User.create!(email: "p#{SecureRandom.hex(3)}@ex.com", name: 'P'))
  end
  let(:qualif) { PipelineStage.create!(pipeline: pipeline, name: 'Qualificação', position: 1) }
  let(:perdido) { PipelineStage.create!(pipeline: pipeline, name: 'Perdido', position: 2) }
  let(:bot) do
    AgentBot.create!(name: 'Agente Incon', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x', bot_provider: 'evo_ai', api_key: 'chave-do-agente',
                     bot_config: { 'failure_watch' => { 'enabled' => true, 'pipeline_id' => pipeline.id, 'pipeline_stage_id' => qualif.id,
                                                        'disqualified_pipeline_stage_id' => perdido.id } })
  end
  let!(:abi) { AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending]) }
  let(:contact) { Contact.create!(name: 'Lead sintético') }
  let(:conversation) do
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
  end

  before do
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(AgentBotListener.instance).to receive(:message_created)
  end

  def call(key)
    post '/public/api/v1/agent_bots/disable_ai', params: { conversation_id: conversation.id, motivo: 'só "?" e perfil sem posts' }.to_json,
                                                 headers: { 'X-API-Key' => key, 'Content-Type' => 'application/json' }
  end

  it 'recusa chave errada' do
    call('outra')
    expect(response).to have_http_status(:unauthorized)
    expect(conversation.reload.label_list).to be_empty
  end

  it 'desativa a IA, move o card para Perdido e é idempotente' do
    call('chave-do-agente')
    expect(response).to have_http_status(:ok)
    expect(conversation.reload.label_list).to eq(['ia-desativada'])
    expect(abi.reload.should_process_conversation?(conversation)).to be false
    expect(PipelineItem.find_by(conversation_id: conversation.id).pipeline_stage_id).to eq(perdido.id)
    note = conversation.messages.where(private: true).last
    expect(note.content).to include('desqualificado', 'perfil sem posts')
    call('chave-do-agente')
    expect(response.parsed_body['result']).to eq('ja_desativada')
    expect(conversation.messages.where(private: true).count).to eq(1)
  end
end
