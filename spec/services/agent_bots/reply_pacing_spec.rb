require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

# Etapa 10 (10/12/2026): ritmo humano das respostas do agente nativo — digitação proporcional ao texto (com teto),
# "digitando" no Instagram e resposta quebrada nas linhas "---" do agente, sem quebrar frase.
RSpec.describe AgentBots::ReplyPacing do
  include ActiveJob::TestHelper

  let(:pacing) { described_class.new('enabled' => true) }

  describe '#split' do
    it 'comentário e pergunta em mensagens separadas' do
      text = "10 revendedores já é uma base inicial boa para organizar e crescer.\n---\nHoje o maior desafio aí é trazer novos revendedores?"
      expect(pacing.split(text)).to eq(['10 revendedores já é uma base inicial boa para organizar e crescer.',
                                        'Hoje o maior desafio aí é trazer novos revendedores?'])
    end

    it 'sem separador: uma mensagem só, com os parágrafos intactos' do
      text = "Oi, Carla! Seja bem-vinda.\n\nA Incon ajuda marcas com revendedoras.\n\nHoje você trabalha com revendedoras?"
      expect(pacing.split(text)).to eq([text])
    end

    it 'nunca quebra no meio de frase' do
      text = "Que bom que você trabalha com\n---\nconsignado de semijoias.\n---\nQuantas revendedoras você tem hoje?"
      expect(pacing.split(text)).to eq(['Que bom que você trabalha com consignado de semijoias.', 'Quantas revendedoras você tem hoje?'])
    end

    it 'no máximo 3 partes; o resto volta para a última' do
      expect(pacing.split("A.\n---\nB.\n---\nC.\n---\nD?")).to eq(['A.', 'B.', "C.\n\nD?"])
    end

    it 'ignora partes vazias' do
      expect(pacing.split("---\nOi!\n---\n\n---\n")).to eq(['Oi!'])
    end
  end

  describe '#typing_seconds' do
    it '1500 caracteres/min com mínimo de 2 s e teto de 6 s (primeira) / 12 s (seguintes)' do
      expect(pacing.typing_seconds('Oi!', 0)).to eq(2.0)
      expect(pacing.typing_seconds('x' * 100, 0)).to eq(4.0)
      expect(pacing.typing_seconds('x' * 400, 0)).to eq(6.0)
      expect(pacing.typing_seconds('x' * 400, 1)).to eq(12.0)
    end
  end

  describe '#seconds_before' do
    it 'espera ao menos after_media_seconds depois de uma parte com imagem' do
      parts = ["[imagem: apresentacao]\nA Incon é especializada.", 'Falta pouco! Quanto de estoque?', 'Ok.']
      expect(pacing.seconds_before(parts, 0)).to eq(pacing.typing_seconds(parts[0], 0))
      expect(pacing.seconds_before(parts, 1)).to eq(18.0)
      expect(pacing.seconds_before(parts, 2)).to eq(pacing.typing_seconds(parts[2], 2))
      expect(described_class.new('after_media_seconds' => 0).seconds_before(parts, 1)).to eq(pacing.typing_seconds(parts[1], 1))
    end
  end

  it 'desligado por padrão ({})' do
    expect(described_class.new({}).enabled?).to be false
  end

  describe 'postback do Bot Runtime e AgentBots::PacedReplyJob' do
    let(:channel) { Channel::Instagram.create!(instagram_id: "ig#{SecureRandom.hex(4)}", access_token: 'tok', expires_at: 30.days.from_now) }
    let(:box) { Inbox.create!(name: 'inconvendas', channel: channel, enable_auto_assignment: false) }
    let(:bot) do
      AgentBot.create!(name: 'Agente Incon', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x', bot_provider: 'evo_ai', api_key: 'k')
    end
    let!(:processor) { stub_request(:post, %r{http://evo_processor:8000/api/v1/sessions/}).to_return(status: 201, body: '{}') }
    let!(:subscribe) { stub_request(:post, /subscribed_apps/).to_return(status: 200, body: '{"success":true}') }
    let!(:abi) do
      AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending],
                            reply_pacing: { 'enabled' => true })
    end
    let(:contact) { Contact.create!(name: 'Carla') }
    let(:conversation) do
      ci = ContactInbox.create!(inbox: box, contact: contact, source_id: 'igsid-1')
      Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
    end
    let!(:typing) { stub_request(:post, %r{graph\.instagram\.com/v23\.0/.+/messages}).to_return(status: 200, body: '{}') }

    before do
      ActiveJob::Base.queue_adapter = :test
      allow(ActionCableListener.instance).to receive(:message_created)
      allow(ActionCableListener.instance).to receive(:message_updated)
      allow(AgentBotListener.instance).to receive(:message_created)
      allow_any_instance_of(AgentBots::PacedReplyJob).to receive(:pause) # rubocop:disable RSpec/AnyInstance
      allow(BotRuntime::Config).to receive(:secret).and_return(nil)
    end

    def bot_replies
      conversation.messages.where(message_type: :outgoing, sender_type: 'AgentBot').reorder(:created_at).pluck(:content)
    end

    it 'o postback enfileira as partes; cada uma sai com "digitando" antes, na ordem, uma vez só', type: :request do
      post "/webhooks/bot_runtime/postback/#{conversation.display_id}",
           params: { content: "40 já é uma base boa para crescer.\n---\nHoje o maior desafio aí é trazer novas revendedoras?",
                     message_type: 'outgoing', content_type: 'text' }.to_json,
           headers: { 'Content-Type' => 'application/json' }
      expect(response).to have_http_status(:ok)
      expect(bot_replies).to be_empty

      job = enqueued_jobs.find { |j| j['job_class'] == 'AgentBots::PacedReplyJob' }
      args = ActiveJob::Arguments.deserialize(job['arguments'])
      AgentBots::PacedReplyJob.perform_now(*args)
      AgentBots::PacedReplyJob.perform_now(*args) # repetido (reinício no meio): não duplica
      expect(bot_replies).to eq(['40 já é uma base boa para crescer.'])

      nxt = enqueued_jobs.select { |j| j['job_class'] == 'AgentBots::PacedReplyJob' }.last
      AgentBots::PacedReplyJob.perform_now(*ActiveJob::Arguments.deserialize(nxt['arguments']))
      expect(bot_replies).to eq(['40 já é uma base boa para crescer.', 'Hoje o maior desafio aí é trazer novas revendedoras?'])
      expect(typing.with(body: hash_including('sender_action' => 'typing_on'))).to have_been_requested.at_least_times(2)
    end

    # Etapa 11 (10/12/2026): no teste da etapa 10 uma parte saiu duas vezes no Direct. Duas execuções da mesma parte ao
    # mesmo tempo: as duas viam "não enviada" durante o "digitando" e as duas criavam a mensagem.
    it 'duas execuções simultâneas da mesma parte: sai uma vez só; a outra volta para a fila sem enviar' do
      args = [conversation.id, bot.id, ['Parte 1.', 'Parte 2?'], 0, 'kc', Time.current.iso8601(3)]
      inner = true
      allow_any_instance_of(AgentBots::PacedReplyJob).to receive(:pause) do # rubocop:disable RSpec/AnyInstance
        if inner
          inner = false
          AgentBots::PacedReplyJob.perform_now(*args) # a 2ª execução chega enquanto a 1ª "digita"
        end
      end
      AgentBots::PacedReplyJob.perform_now(*args)
      expect(bot_replies).to eq(['Parte 1.'])
      parts0 = enqueued_jobs.select { |j| j['job_class'] == 'AgentBots::PacedReplyJob' && j['arguments'][3].zero? }
      expect(parts0.size).to eq(1) # a execução que achou a parte ocupada volta mais tarde (e então só confere)
      expect(parts0.first['scheduled_at']).to be_present

      AgentBots::PacedReplyJob.perform_now(*ActiveJob::Arguments.deserialize(parts0.first['arguments']))
      expect(bot_replies).to eq(['Parte 1.'])
    end

    it 'falha no meio da parte (antes de criar): a trava é solta e a nova tentativa envia uma vez' do
      args = [conversation.id, bot.id, ['Parte única.'], 0, 'kf', Time.current.iso8601(3)]
      calls = 0
      allow_any_instance_of(AgentBots::PacedReplyJob).to receive(:pause) do # rubocop:disable RSpec/AnyInstance
        calls += 1
        raise IOError, 'queda' if calls == 1
      end
      expect { AgentBots::PacedReplyJob.new.perform(*args) }.to raise_error(IOError)
      expect(bot_replies).to be_empty
      AgentBots::PacedReplyJob.new.perform(*args)
      AgentBots::PacedReplyJob.new.perform(*args)
      expect(bot_replies).to eq(['Parte única.'])
    end

    it 'chave de uma parte não confunde com outra (k:1 x k:10)' do
      conversation.messages.create!(inbox: box, message_type: :outgoing, content: 'antiga', sender: bot,
                                    content_attributes: { 'paced_reply_key' => 'kx:10' })
      AgentBots::PacedReplyJob.perform_now(conversation.id, bot.id, %w[a b], 1, 'kx', Time.current.iso8601(3))
      expect(bot_replies).to eq(%w[antiga b])
    end

    it 'alguém da equipe respondeu depois: o resto não sai' do
      user = User.create!(name: 'Ricardo', email: "r#{SecureRandom.hex(3)}@ex.com")
      t = 5.seconds.ago
      conversation.messages.create!(inbox: box, message_type: :outgoing, content: 'Deixa comigo', sender: user, created_at: 1.second.ago)
      AgentBots::PacedReplyJob.perform_now(conversation.id, bot.id, ['Parte 1.', 'Parte 2?'], 0, 'k1', t.iso8601(3))
      expect(bot_replies).to be_empty
    end

    it 'ritmo desligado: o postback cria a mensagem na hora, como antes', type: :request do
      abi.update!(reply_pacing: {})
      post "/webhooks/bot_runtime/postback/#{conversation.display_id}",
           params: { content: "Oi!\n---\nTudo bem?", message_type: 'outgoing', content_type: 'text' }.to_json,
           headers: { 'Content-Type' => 'application/json' }
      expect(bot_replies).to eq(["Oi!\n---\nTudo bem?"])
      expect(enqueued_jobs.count { |j| j['job_class'] == 'AgentBots::PacedReplyJob' }).to eq(0)
    end

    it 'última parte entregue: chama o desligamento da IA do lead (SocialSelling::LeadHandoff.after_bot_reply)' do
      allow(SocialSelling::LeadHandoff).to receive(:after_bot_reply)
      AgentBots::PacedReplyJob.perform_now(conversation.id, bot.id, ['Perfeito!'], 0, 'k2', Time.current.iso8601(3))
      expect(SocialSelling::LeadHandoff).to have_received(:after_bot_reply).once
    end
  end
end
