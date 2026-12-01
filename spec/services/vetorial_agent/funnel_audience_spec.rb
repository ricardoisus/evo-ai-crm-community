require 'rails_helper'
require Rails.root.join('spec/support/vetorial_agent_rig')

RSpec.describe 'Vetorial attends everyone who is in the pipeline' do
  include VetorialAgentRig

  let(:extra_activation) do
    { 'atendimento' => 'all', 'analista' => 'all', 'allowlist' => ['+15550000999'], 'new_contacts_since' => 1.hour.ago.to_i }
  end

  # An old client: known number with history from before the rule.
  def make_old!
    VetorialAgent::KnownContact.import(deployment, [contact.phone_number])
  end

  def state
    VetorialAgent::State.find_by!(conversation: conversation)
  end

  def incoming(text = 'Oi de novo')
    conversation.messages.create!(inbox: box, sender: contact, source: :imported, message_type: :incoming, content: text)
  end

  def add_card_for_contact
    pipeline.add_contact(contact)
  end

  it 'refuses an old contact outside the pipeline and accepts it once it has a card, even a contact card' do
    make_old!
    expect(deployment.eligible?(conversation)).to be false
    add_card_for_contact
    expect(deployment.eligible?(conversation)).to be true
    expect(deployment.eligible?(conversation, 'analista')).to be true
  end

  it 'turns itself on when a refused contact writes again after getting a card' do
    make_old!
    incoming
    expect(state).to be_paused
    expect(state.reason).to eq('fora_da_lista')
    add_card_for_contact
    incoming
    expect(state.reload).not_to be_paused
    expect(VetorialAgent::Event.order(:created_at).last.payload['kind']).to eq('resume')
  end

  it 'stays off after a person writes, even when the contact is in the pipeline' do
    make_old!
    add_card_for_contact
    conversation.messages.create!(inbox: box, source: :imported, message_type: :outgoing, content: 'Aqui é o Ricardo')
    incoming
    expect(state).to be_paused
    expect(state.reason).to eq('humano')
  end

  it 'does not overwrite why a conversation was paused when the contact is refused' do
    conversation.messages.create!(inbox: box, source: :imported, message_type: :outgoing, content: 'Aqui é o Ricardo')
    make_old!
    incoming
    expect(state.reason).to eq('humano')
  end

  it 'uses the card the contact already has instead of creating another one' do
    add_card_for_contact
    run_command('fields', fields: { 'tipo_contato' => 'possivel_cliente', 'segmento' => 'padaria', 'necessidade' => 'vender mais' })
    cards = PipelineItem.where(pipeline_id: pipeline.id)
    expect(cards.count).to eq(1)
    expect(cards.sole.reload.pipeline_stage.name).to eq('Qualificação')
    expect(cards.sole.custom_fields).to include('segmento' => 'padaria')
  end
end
