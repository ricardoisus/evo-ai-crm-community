require 'rails_helper'

RSpec.describe 'Message#sync_message_event com agente atendendo a conversa' do
  let(:box) { Inbox.create!(name: 'Canal com IA', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:bot) do
    AgentBot.create!(name: 'Agente', outgoing_url: "http://evo_processor:8000/api/v1/a2a/#{SecureRandom.uuid}",
                     bot_provider: 'evo_ai', api_key: 'bot-key')
  end
  let(:contact) { Contact.create!(name: 'Lead sintético') }
  let(:conversation) do
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
  end
  let(:user) { User.create!(name: 'Operador', email: "op-#{SecureRandom.hex(4)}@example.com") }

  before do
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(AgentBotListener.instance).to receive(:message_created)
    AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending])
    allow(AgentBots::SessionSyncService).to receive(:add_event_for_message)
  end

  def create_message(**attrs)
    conversation.messages.create!({ inbox: box, content: 'texto' }.merge(attrs))
  end

  it 'sincroniza mensagem enviada por pessoa/API (o processor não a viu)' do
    message = create_message(message_type: :outgoing, sender: user, content: 'Oi! Hoje você trabalha com revendedoras?')
    expect(AgentBots::SessionSyncService).to have_received(:add_event_for_message).with(message)
  end

  it 'não sincroniza a resposta do próprio agente' do
    create_message(message_type: :outgoing, sender: bot)
    expect(AgentBots::SessionSyncService).not_to have_received(:add_event_for_message)
  end

  it 'não sincroniza mensagem recebida (o processor já a recebe)' do
    create_message(message_type: :incoming, sender: contact)
    expect(AgentBots::SessionSyncService).not_to have_received(:add_event_for_message)
  end

  it 'não sincroniza nota privada' do
    create_message(message_type: :outgoing, sender: user, private: true)
    expect(AgentBots::SessionSyncService).not_to have_received(:add_event_for_message)
  end
end
