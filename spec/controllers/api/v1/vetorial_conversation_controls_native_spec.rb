# frozen_string_literal: true

require 'rails_helper'

# Interruptor "Atendimento por IA" para agente nativo (sem implantação Vetorial), 10/12/2026: etiqueta ia-desativada.
RSpec.describe Api::V1::VetorialConversationControlsController, type: :controller do
  let(:user) { User.create!(email: "ia-#{SecureRandom.hex(3)}@example.com", name: 'Ricardo') }
  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:bot) { AgentBot.create!(name: 'Agente', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x', bot_provider: 'evo_ai', api_key: 'k') }
  let(:contact) { Contact.create!(name: 'Ana') }
  let(:conversation) do
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
  end

  before do
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(controller).to receive(:authenticate_request!) { Current.user = user }
    allow(controller).to receive(:check_permission!).and_return(true)
    allow(controller).to receive(:has_user_permission?).and_return(true)
    allow(user).to receive(:assigned_inboxes).and_return(Inbox.where(id: box.id))
  end

  after { Current.reset }

  it 'caixa sem agente: 404 (o interruptor some)' do
    get :show, params: { conversation_id: conversation.id }
    expect(response.status).to eq(404)
  end

  it 'desliga e religa o agente nativo pela etiqueta ia-desativada, com nota privada' do
    abi = AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending])
    get :show, params: { conversation_id: conversation.id }
    expect(response.parsed_body['data']).to include('paused' => false, 'eligible' => true, 'native' => true, 'mode' => 'all',
                                                    'health' => 'healthy', 'version' => 0)

    post :pause, params: { conversation_id: conversation.id, version: 0 }, as: :json
    expect(response.parsed_body['data']).to include('paused' => true, 'reason' => 'ia_desativada')
    expect(conversation.reload.label_list).to include('ia-desativada')
    label = Label.find_by(title: 'ia-desativada')
    expect(abi.reload.ignored_label_ids.map(&:to_s)).to include(label.id.to_s)
    expect(abi.should_process_conversation?(conversation)).to be false
    expect(conversation.messages.where(private: true).last.content).to include('DESLIGADO')

    conversation.update!(assignee_id: user.id)
    post :resume, params: { conversation_id: conversation.id, version: 0, clear_assignee: true }, as: :json
    expect(response.parsed_body['data']).to include('paused' => false)
    conversation.reload
    expect(conversation.label_list).not_to include('ia-desativada')
    expect(conversation.assignee_id).to be_nil
    expect(abi.should_process_conversation?(conversation)).to be true
    expect(conversation.messages.where(private: true).last.content).to include('RELIGADO')
  end
end
