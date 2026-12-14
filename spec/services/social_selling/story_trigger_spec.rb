require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

# Resposta "venda/vendas" a um Story -> mesmo diagnóstico do comentário (Incon, 13/12/2026).
RSpec.describe SocialSelling::StoryTrigger do
  ST_IG = '17841412488365232'.freeze

  let(:channel) do
    stub_request(:post, %r{graph\.instagram\.com/v23\.0/\d+/subscribed_apps}).to_return(status: 200, body: '{"success":true}')
    Channel::Instagram.create!(instagram_id: ST_IG, access_token: 'tok-teste', expires_at: 30.days.from_now)
  end
  let(:box) { Inbox.create!(name: 'inconvendas', channel: channel, enable_auto_assignment: false) }
  let(:enabled) { true }
  let(:extra_config) { {} }
  let!(:setting) do
    SocialSellingSetting.create!(inbox: box, enabled: true,
                                 config: { 'story_trigger_enabled' => enabled, 'exclude_usernames' => ['incon.semijoias'] }.merge(extra_config))
  end
  let(:contact) do
    Contact.create!(name: 'Ana Souza', additional_attributes: { 'social_instagram_user_name' => 'ana.souza' })
  end
  let!(:contact_inbox) { ContactInbox.create!(contact: contact, inbox: box, source_id: '555') }
  let(:conversation) { Conversation.create!(inbox: box, contact: contact, contact_inbox: contact_inbox) }
  let(:story_attrs) { { 'story_id' => '1789', 'story_sender' => ST_IG, 'story_url' => 'https://cdn.example/story.jpg' } }

  before do
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
    allow(SocialSellingListener.instance).to receive(:message_created)
    allow(Instagram::AmhSafety).to receive(:blocked_inbox?).and_return(false)
  end

  def incoming(text = 'Vendas', attrs: story_attrs, conv: conversation)
    conv.messages.create!(inbox_id: box.id, message_type: :incoming, content: text, content_attributes: attrs,
                          sender: conv.contact)
  end

  it 'marca a conversa em modo diagnóstico quando a primeira mensagem é "Vendas" em resposta a um Story' do
    message = incoming
    event = described_class.observe(message)

    expect(event).to have_attributes(status: 'iniciado', igsid: '555', username: 'ana.souza', media_id: '1789', text: 'Vendas')
    state = SocialSelling::Diagnostic.state(conversation.reload)
    expect(state).to include('source' => 'story', 'comment_text' => 'Vendas', 'media_id' => '1789', 'username' => 'ana.souza')
    expect(SocialSelling::Diagnostic.active?(conversation)).to be true
  end

  it 'não repete para a mesma mensagem' do
    message = incoming
    expect { 2.times { described_class.observe(message) } }.to change(SocialSellingCommentEvent, :count).by(1)
  end

  it 'monta a origem e o lead com o gatilho do Story' do
    described_class.observe(incoming)
    conversation.reload
    expect(SocialSelling::Diagnostic.origin_line(conversation, 'ana.souza')).to include('Resposta "Vendas" a um Story')
    extras = SocialSelling::Diagnostic.lead_extras(conversation, 'marca' => 'Marca de semijoias')
    expect(extras[:origem]).to eq(SocialSelling::Diagnostic::ORIGIN)
    expect(extras[:comentario]).to include(texto: 'Vendas', publicacao_id: '1789', gatilho: 'story')
  end

  it 'aceita story_url sem story_id (anúncio no Story)' do
    described_class.observe(incoming(attrs: { 'story_id' => nil, 'story_url' => 'https://cdn.example/ad.jpg' }))
    expect(SocialSelling::Diagnostic.active?(conversation.reload)).to be true
    extras = SocialSelling::Diagnostic.lead_extras(conversation, 'marca' => 'Marca de semijoias')
    expect(extras[:comentario]).not_to have_key(:publicacao_id) # a URL nunca vira identificador
    expect(extras[:comentario]).to include(story_url: 'https://cdn.example/ad.jpg', gatilho: 'story')
  end

  context 'quando a pessoa já tinha conversa ou triagem' do
    it 'reinicia a sequência (decisão de Ricardo, 14/12/2026): mensagens, atividade, convite do comentário e histórico do Direct' do
      conversation.messages.create!(inbox_id: box.id, message_type: :outgoing, content: 'Oi!')
      conversation.messages.create!(inbox_id: box.id, message_type: :activity, content: 'atribuída')
      SocialSellingCommentEvent.create!(inbox: box, comment_id: '1801', igsid: '555', status: 'enviado')
      SocialSellingDirectThread.create!(inbox: box, username: 'ana.souza', seen_at: Time.current)
      expect(described_class.observe(incoming)).to be_a(SocialSellingCommentEvent)
      expect(SocialSelling::Diagnostic.active?(conversation.reload)).to be true
    end

    it 'recomeça do zero um diagnóstico antigo e parado' do
      SocialSelling::Diagnostic.write!(conversation, { 'started_at' => 3.days.ago.iso8601, 'reminded_at' => 2.days.ago.iso8601 })
      described_class.observe(incoming(conv: conversation.reload))
      state = SocialSelling::Diagnostic.state(conversation.reload)
      expect(state['reminded_at']).to be_nil
      expect(Time.zone.parse(state['started_at'])).to be > 1.minute.ago
    end
  end

  context 'com falha na gravação' do
    it 'desfaz o evento e permite repetir a mesma mensagem' do
      message = incoming
      allow(SocialSelling::Diagnostic).to receive(:start!).and_raise(ActiveRecord::StatementInvalid, 'falha')
      expect { described_class.observe(message) }.to raise_error(ActiveRecord::StatementInvalid)
      expect(SocialSellingCommentEvent.count).to eq(0)
      allow(SocialSelling::Diagnostic).to receive(:start!).and_call_original
      expect(described_class.observe(message)).to be_a(SocialSellingCommentEvent)
      expect(SocialSelling::Diagnostic.active?(conversation.reload)).to be true
    end
  end

  context 'quando não é deste fluxo' do
    it 'ignora mensagem que não responde a um Story' do
      expect(described_class.observe(incoming(attrs: {}))).to be_nil
      expect(SocialSelling::Diagnostic.active?(conversation.reload)).to be false
    end

    it 'ignora frase longa que só cita "vendas" (conversa de verdade)' do
      frase = 'Eu tô procurando, quero fazer esse movimento com vocês porque preciso aumentar minhas vendas'
      expect(described_class.observe(incoming(frase))).to be_nil
      expect(SocialSelling::Diagnostic.active?(conversation.reload)).to be false
    end

    it 'aceita resposta curta com a palavra' do
      expect(described_class.observe(incoming('Quero vendas!!'))).to be_a(SocialSellingCommentEvent)
    end

    it 'ignora Story sem a palavra-chave' do
      expect(described_class.observe(incoming('Lindo!'))).to be_nil
      expect(described_class.observe(incoming('vendedora'))).to be_nil
    end

    it 'ignora com o gatilho desligado (padrão)' do
      setting.update!(config: setting.config.merge('story_trigger_enabled' => false))
      expect(described_class.observe(incoming)).to be_nil
      expect(SocialSellingCommentEvent.count).to eq(0)
    end

    it 'ignora mensagem de saída' do
      out = conversation.messages.create!(inbox_id: box.id, message_type: :outgoing, content: 'vendas', content_attributes: story_attrs)
      expect(described_class.observe(out)).to be_nil
    end

    it 'ignora conta excluída' do
      contact.update!(additional_attributes: { 'social_instagram_user_name' => 'incon.semijoias' })
      expect(described_class.observe(incoming)).to be_nil
    end

    it 'ignora quem já virou lead (IA desligada, cadastro já enviado)' do
      SocialSelling::Diagnostic.write!(conversation, { 'started_at' => 3.days.ago.iso8601 })
      Conversation.where(id: conversation.id).update_all(
        "additional_attributes = additional_attributes || '{\"social_lead\":{\"status\":\"enviado\"}}'::jsonb"
      )
      expect(described_class.observe(incoming(conv: conversation.reload))).to be_nil
    end

    it 'ignora conversa com a IA desativada (a equipe assumiu)' do
      conversation.update_labels(['ia-desativada'])
      expect(described_class.observe(incoming)).to be_nil
    end

    it 'não zera um diagnóstico em andamento (menos de 24 h)' do
      described_class.observe(incoming)
      expect(described_class.observe(incoming('Vendas'))).to be_nil
    end

    it 'respeita a lista de teste' do
      setting.update!(config: setting.config.merge('comment_only_usernames' => ['oricardohenrique_']))
      expect(described_class.observe(incoming)).to be_nil
      contact.update!(additional_attributes: { 'social_instagram_user_name' => 'oricardohenrique_' })
      expect(described_class.observe(incoming)).to be_a(SocialSellingCommentEvent)
    end

    it 'não assume o escopo AMH' do
      allow(Instagram::AmhSafety).to receive(:blocked_inbox?).and_return(true)
      expect(described_class.observe(incoming)).to be_nil
    end
  end

  describe 'despacho até o agente (SyncDispatcher)' do
    let(:seen) { {} }

    before do
      allow(SocialSellingListener.instance).to receive(:message_created).and_call_original
      allow(AgentBotListener.instance).to receive(:message_created) do |event|
        msg = event.data[:message]
        seen[msg.id] = SocialSelling::Diagnostic.active?(msg.conversation.reload)
      end
    end

    def dispatch(message)
      SyncDispatcher.new.dispatch('message.created', Time.current, message: message)
      seen[message.id]
    end

    it 'Story elegível chega ao agente com o diagnóstico já marcado' do
      expect(dispatch(incoming)).to be true
    end

    it 'DM comum com "Vendas" (sem Story) chega ao agente sem diagnóstico' do
      expect(dispatch(incoming(attrs: {}))).to be false
    end

    it 'Story inelegível com "Vendas" (conta excluída) chega ao agente sem diagnóstico' do
      contact.update!(additional_attributes: { 'social_instagram_user_name' => 'incon.semijoias' })
      expect(dispatch(incoming)).to be false
    end
  end
end
