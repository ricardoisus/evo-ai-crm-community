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
  end

  context 'quando não é deste fluxo' do
    it 'ignora mensagem que não responde a um Story' do
      expect(described_class.observe(incoming(attrs: {}))).to be_nil
      expect(SocialSelling::Diagnostic.active?(conversation.reload)).to be false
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

    it 'ignora quem já tinha conversa com a conta' do
      conversation.messages.create!(inbox_id: box.id, message_type: :outgoing, content: 'Oi!')
      expect(described_class.observe(incoming)).to be_nil
    end

    it 'ignora quem já recebeu o convite do comentário' do
      SocialSellingCommentEvent.create!(inbox: box, comment_id: '1801', igsid: '555', status: 'enviado')
      expect(described_class.observe(incoming)).to be_nil
    end

    it 'ignora quem já virou lead em outra conversa' do
      other = Conversation.create!(inbox: box, contact: contact, contact_inbox: contact_inbox,
                                   additional_attributes: { 'social_lead' => { 'status' => 'enviado' } })
      other.messages.create!(inbox_id: box.id, message_type: :incoming, content: 'oi')
      expect(described_class.observe(incoming)).to be_nil
    end

    it 'não reinicia uma conversa que já está em diagnóstico' do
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

  it 'é chamado pelo SocialSellingListener antes do agente' do
    allow(SocialSellingListener.instance).to receive(:message_created).and_call_original
    message = incoming
    SocialSellingListener.instance.message_created(Events::Base.new('message.created', Time.current, message: message))
    expect(SocialSelling::Diagnostic.active?(conversation.reload)).to be true
  end
end
