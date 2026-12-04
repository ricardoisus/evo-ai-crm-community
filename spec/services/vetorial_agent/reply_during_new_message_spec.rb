require 'rails_helper'
require_relative '../../support/vetorial_agent_rig'

RSpec.describe 'Vetorial agent reply while the contact keeps writing' do
  include VetorialAgentRig

  def state
    VetorialAgent::State.find_by!(conversation: conversation)
  end

  def write(type, content)
    sender = type == :incoming ? contact : nil
    conversation.messages.create!(inbox: box, sender: sender, source: :imported, message_type: type, content: content,
                                  content_attributes: type == :incoming ? {} : { 'evolution_origin' => 'human_device' })
  end

  it 'accepts and delivers the prepared reply after new messages from the contact' do
    prepared = state.version
    run_command('send', key: 'first', version: prepared, text: 'Primeiro')
    write(:incoming, 'Mais uma coisa')
    result = run_command('send', key: 'second', version: prepared, text: 'Segundo')
    expect(state.reply_floor).to be <= prepared
    expect(result['status']).to eq('pending')
    transport = instance_double(VetorialAgent::Transport, send_text: 'wamid-synthetic')
    allow(VetorialAgent::Transport).to receive(:new).and_return(transport)
    command = VetorialAgent::Command.find_by!(key: 'second')
    VetorialAgent::SendJob.perform_now(command.id)
    expect(command.reload.status).to eq('sent')
  end

  it 'stops as soon as a person takes over' do
    prepared = state.version
    write(:incoming, 'Oi de novo')
    write(:outgoing, 'Eu assumo')
    expect { run_command('send', version: prepared, text: 'Não enviar') }.to raise_error(VetorialAgent::Bridge::Rejected)
  end

  it 'keeps requiring the current version for everything that is not the reply' do
    prepared = state.version
    write(:incoming, 'Mudou')
    expect { run_command('fields', version: prepared, fields: {}) }.to raise_error(VetorialAgent::Bridge::Rejected)
  end
end
