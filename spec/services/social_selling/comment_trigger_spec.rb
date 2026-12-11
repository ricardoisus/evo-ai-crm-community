require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

# Comentário "venda/vendas" -> resposta privada com botão -> diagnóstico pelo Direct (Incon, 10/12/2026).
RSpec.describe SocialSelling::CommentTrigger do
  include ActiveJob::TestHelper

  CT_IG = '17841412488365232'.freeze
  CT_GRAPH = 'https://graph.instagram.com/v23.0'.freeze

  let(:channel) do
    stub_request(:post, %r{graph\.instagram\.com/v23\.0/\d+/subscribed_apps}).to_return(status: 200, body: '{"success":true}')
    Channel::Instagram.create!(instagram_id: CT_IG, access_token: 'tok-teste', expires_at: 30.days.from_now)
  end
  let(:box) { Inbox.create!(name: 'inconvendas', channel: channel, enable_auto_assignment: false) }
  let(:enabled) { true }
  let!(:setting) do
    SocialSellingSetting.create!(inbox: box, enabled: true,
                                 config: { 'comment_trigger_enabled' => enabled, 'exclude_usernames' => ['incon.semijoias'] })
  end
  let(:sent) { [] }
  let(:public_replies) { [] }
  let(:private_status) { 200 }
  let!(:messages_api) do
    stub_request(:post, "#{CT_GRAPH}/#{CT_IG}/messages").to_return do |req|
      sent << JSON.parse(req.body)
      body = private_status == 200 ? { recipient_id: '555', message_id: "mid-#{sent.size}" } : { error: { code: 10 } }
      { status: private_status, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
    end
  end
  let!(:replies_api) do
    stub_request(:post, %r{#{CT_GRAPH}/\d+/replies}o).to_return do |req|
      public_replies << req.body
      { status: 200, body: { id: '999' }.to_json, headers: { 'Content-Type' => 'application/json' } }
    end
  end
  let!(:profile_api) do
    stub_request(:get, %r{graph\.instagram\.com/.*/\d+}).to_return(status: 200, body: { name: 'Ana Paula Souza', username: 'ana.souza' }.to_json,
                                                                   headers: { 'Content-Type' => 'application/json' })
  end

  def comment(id: '1801', text: 'Vendas!!', from_id: '555', username: 'ana.souza', field: 'comments')
    { 'id' => CT_IG, 'time' => Time.current.to_i,
      'changes' => [{ 'field' => field, 'value' => { 'id' => id, 'text' => text, 'from' => { 'id' => from_id, 'username' => username },
                                                     'media' => { 'id' => '1802' } } }] }
  end

  before do
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
    stub_request(:post, /evo_processor/).to_return(status: 201, body: '{}')
    stub_request(:post, %r{graph\.instagram\.com/v23\.0/\d+/subscribed_apps}).to_return(status: 200, body: '{"success":true}')
  end

  describe '.match?' do
    it 'casa a palavra inteira, sem maiúscula nem acento' do
      %w[venda Vendas VENDAS vendas!! vênda].each { |t| expect(described_class.match?(t, %w[venda vendas])).to be(true), t }
      expect(described_class.match?('quero saber de VENDAS por favor', %w[venda vendas])).to be true
      expect(described_class.match?('vendedora', %w[venda vendas])).to be false
      expect(described_class.match?('revendas', %w[venda vendas])).to be false
      expect(described_class.match?('vendas股', %w[venda vendas])).to be false
      expect(described_class.match?('vendas_novas', %w[venda vendas])).to be false
      expect(described_class.match?('😂😂', %w[venda vendas])).to be false
    end
  end

  describe '.first_name' do
    it 'usa o primeiro nome de pessoa e recusa nome de marca' do
      expect(described_class.first_name('Ana Paula Souza')).to eq('Ana')
      expect(described_class.first_name('Joias da Ana Store')).to be_nil
      expect(described_class.first_name('Brilho Semijoias')).to be_nil
      expect(described_class.first_name(nil)).to be_nil
      expect(described_class.first_name('🌸 Bia')).to be_nil
    end
  end

  describe '.ingest' do
    it 'grava o comentário e agenda a resposta uma vez só (idempotente por comentário)' do
      box
      expect { 2.times { described_class.ingest(comment) } }.to change(SocialSellingCommentEvent, :count).by(1)
      ev = SocialSellingCommentEvent.last
      expect(ev).to have_attributes(status: 'recebido', igsid: '555', username: 'ana.souza', media_id: '1802', text: 'Vendas!!')
      expect(enqueued_jobs.count { |j| j['job_class'] == 'SocialSelling::CommentReplyJob' }).to eq(1)
    end

    it 'ignora palavra que não casa e comentário da própria conta' do
      box
      described_class.ingest(comment(text: 'Amei a vendedora'))
      described_class.ingest(comment(id: '1803', from_id: CT_IG, text: 'vendas'))
      expect(SocialSellingCommentEvent.count).to eq(0)
    end

    it 'com lista de teste, só responde as contas dela' do
      box
      setting.update!(config: setting.config.merge('comment_only_usernames' => ['@oricardohenrique_']))
      described_class.ingest(comment)
      expect(SocialSellingCommentEvent.count).to eq(0)
      described_class.ingest(comment(id: '1804', from_id: '556', username: 'oricardohenrique_'))
      expect(SocialSellingCommentEvent.pluck(:username)).to eq(['oricardohenrique_'])
    end

    it 'conta da lista de teste passa mesmo com conversa existente, mas não repete' do
      box
      setting.update!(config: setting.config.merge('comment_only_usernames' => ['ana.souza']))
      SocialSellingDirectThread.create!(inbox: box, username: 'ana.souza', seen_at: Time.current)
      described_class.ingest(comment)
      ev = SocialSellingCommentEvent.last
      described_class.new(CT_IG).reply!(ev)
      expect(ev.reload.status).to eq('enviado')
      described_class.ingest(comment(id: '1805'))
      ev2 = SocialSellingCommentEvent.find_by(comment_id: '1805')
      described_class.new(CT_IG).reply!(ev2)
      expect(ev2.reload).to have_attributes(status: 'ignorado', reason: 'repetido')
    end

    context 'com o gatilho desligado (padrão)' do
      let(:enabled) { false }

      it 'não faz nada' do
        box
        described_class.ingest(comment)
        expect(SocialSellingCommentEvent.count).to eq(0)
      end
    end

    it 'ignora o comentário sem assinatura validada no webhook' do
      Webhooks::InstagramEventsJob.perform_now([comment.with_indifferent_access])
      expect(SocialSellingCommentEvent.count).to eq(0)
    end

    it 'não assume o escopo AMH mesmo com a configuração ligada' do
      allow(Instagram::AmhSafety).to receive(:blocked_inbox?).with(box).and_return(true)
      expect(described_class.ingest(comment)).to be_nil
      expect(SocialSellingCommentEvent.count).to eq(0)
    end

    it 'vem do Webhooks::InstagramEventsJob (entry.changes)' do
      box
      Webhooks::InstagramEventsJob.perform_now([comment.with_indifferent_access], verified_meta: true)
      expect(SocialSellingCommentEvent.count).to eq(1)
    end
  end

  describe '.reply!' do
    let(:event) { box && described_class.ingest(comment) }

    it 'manda UMA resposta privada pelo comment_id com o botão e a resposta pública sorteada' do
      described_class.reply!(event.id)
      expect(sent.size).to eq(1)
      body = sent.first
      expect(body['recipient']).to eq('comment_id' => '1801')
      payload = body.dig('message', 'attachment', 'payload')
      expect(payload['text']).to start_with('Oi, Ana! Vi seu comentário 😊')
      expect(payload['text']).to include('Para liberar seu diagnóstico gratuito')
      button = payload['buttons'].first
      expect(button).to include('type' => 'postback', 'title' => 'Liberar diagnóstico', 'payload' => "ssdiag:#{event.id}")
      expect(button['title'].length).to be <= 20
      expect(event.reload).to have_attributes(status: 'enviado', private_reply_message_id: 'mid-1', public_reply_state: 'enviado')
      expect(SocialSellingSetting::DEFAULTS['comment_public_replies']).to include(event.public_reply_text)
      expect(public_replies.size).to eq(1)
    end

    it 'sem nome de pessoa no perfil, fala só "Oi!"' do
      stub_request(:get, %r{graph\.instagram\.com/.*/555}).to_return(status: 400, body: { error: { code: 230 } }.to_json)
      described_class.reply!(event.id)
      expect(sent.first.dig('message', 'attachment', 'payload', 'text')).to start_with('Oi! Vi seu comentário')
    end

    it 'não repete: segundo job do mesmo comentário não envia' do
      2.times { described_class.reply!(event.id) }
      expect(sent.size).to eq(1)
    end

    it 'o mesmo perfil comentando de novo é ignorado' do
      described_class.reply!(event.id)
      again = described_class.ingest(comment(id: '1900', text: 'venda'))
      described_class.reply!(again.id)
      expect(again.reload).to have_attributes(status: 'ignorado', reason: 'repetido')
      expect(sent.size).to eq(1)
    end

    it 'ignora quem já conversa com a conta (conversa_existente)' do
      contact = Contact.create!(name: 'Ana')
      ci = ContactInbox.create!(inbox: box, contact: contact, source_id: '555')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'oi')
      described_class.reply!(event.id)
      expect(event.reload).to have_attributes(status: 'ignorado', reason: 'conversa_existente')
      expect(sent).to be_empty
    end

    it 'ignora prospect do Social Selling já em conversa e contas excluídas' do
      SocialSellingProspect.create!(inbox: box, username: 'ana.souza', status: 'conversa_existente', origin: 'seguidor_existente')
      described_class.reply!(event.id)
      expect(event.reload.reason).to eq('conversa_existente')

      other = described_class.ingest(comment(id: '1950', from_id: '777', username: 'incon.semijoias'))
      described_class.reply!(other.id)
      expect(other.reload.reason).to eq('conta_excluida')
      expect(sent).to be_empty
    end

    it 'ignora lead associado pelo perfil do contato, mesmo com outro id do Instagram' do
      contact = Contact.create!(name: 'Ana', additional_attributes: { 'social_instagram_user_name' => 'ana.souza' })
      ci = ContactInbox.create!(inbox: box, contact: contact, source_id: 'outro-id')
      Conversation.create!(inbox: box, contact: contact, contact_inbox: ci,
                           additional_attributes: { 'social_lead' => { 'status' => 'enviado' } })
      described_class.reply!(event.id)
      expect(event.reload.reason).to eq('lead_enviado')
      expect(sent).to be_empty
    end

    it 'impede a abertura do Social Selling após o convite' do
      prospect = SocialSellingProspect.create!(inbox: box, username: 'ana.souza', status: 'triado', origin: 'novo_seguidor')
      described_class.reply!(event.id)
      expect(SocialSelling::ExistingConversation.source(setting, prospect)).to eq(:diagnostic)
    end

    it 'comentário com mais de 7 dias fica de fora (a Meta recusa a resposta privada)' do
      old_event = described_class.ingest(comment.merge('time' => 8.days.ago.to_i))
      described_class.reply!(old_event.id)
      expect(old_event.reload).to have_attributes(status: 'ignorado', reason: 'fora_do_prazo')
    end

    context 'quando a Meta responde 500' do
      let(:private_status) { 500 }

      it 'fica incerto, sem resposta pública e sem nova tentativa' do
        described_class.reply!(event.id)
        expect(event.reload).to have_attributes(status: 'incerto')
        expect(public_replies).to be_empty
        described_class.reply!(event.id)
        expect(sent.size).to eq(1)
      end
    end

    it 'com o gatilho desligado depois da chegada, não envia' do
      ev = event
      setting.update!(config: setting.config.merge('comment_trigger_enabled' => false))
      described_class.reply!(ev.id)
      expect(event.reload).to have_attributes(status: 'ignorado', reason: 'desligado')
    end
  end

  describe 'toque no botão' do
    let(:event) do
      box
      ev = described_class.ingest(comment)
      described_class.reply!(ev.id)
      ev.reload
    end

    def postback(sender: '555', mid: 'pb-1')
      { 'sender' => { 'id' => sender }, 'recipient' => { 'id' => CT_IG }, 'timestamp' => (Time.current.to_f * 1000).to_i,
        'postback' => { 'mid' => mid, 'title' => 'Liberar diagnóstico', 'payload' => event.postback_payload } }
    end

    it 'grava convite e toque na conversa e liga o modo diagnóstico' do
      entry = { 'id' => CT_IG, 'time' => Time.current.to_i, 'messaging' => [postback] }.with_indifferent_access
      Webhooks::InstagramEventsJob.perform_now([entry], verified_meta: true)
      conv = Conversation.last
      expect(conv.messages.where(message_type: :outgoing).pluck(:content).first).to start_with('Oi, Ana! Vi seu comentário')
      expect(conv.messages.where(message_type: :outgoing).pick(:source_id)).to eq('mid-1')
      expect(conv.messages.where(message_type: :incoming).pluck(:content)).to eq(['Liberar diagnóstico'])
      expect(SocialSelling::Diagnostic.state(conv.reload)).to include('comment_id' => '1801', 'comment_text' => 'Vendas!!')
      expect(event.reload).to have_attributes(status: 'iniciado', conversation_id: conv.id)
      expect(sent.size).to eq(1) # o convite gravado não é reenviado

      described_class.postback(postback(mid: 'pb-2').with_indifferent_access, channel)
      expect(conv.messages.where(message_type: :incoming).count).to eq(1)
    end

    it 'ignora toque sem convite enviado' do
      event.update!(status: 'falhou')
      described_class.postback(postback.with_indifferent_access, channel)
      expect(Conversation.count).to eq(0)
    end

    it 'ignora toque de outra pessoa com o mesmo payload' do
      described_class.postback(postback(sender: '999').with_indifferent_access, channel)
      expect(Conversation.count).to eq(0)
      expect(event.reload.status).to eq('enviado')
    end
  end
end
