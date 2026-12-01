require 'rails_helper'
require Rails.root.join('spec/support/vetorial_agent_rig')

RSpec.describe 'Vetorial pipeline card and meeting record' do
  include VetorialAgentRig

  def card
    conversation.pipeline_items.reload.find_by(pipeline_id: pipeline.id)
  end

  def stage
    card.pipeline_stage.reload.name
  end

  def notes
    conversation.messages.where(private: true).pluck(:content).join("\n")
  end

  def fields(values, key)
    run_command('fields', key: key, fields: values)
  end

  it 'creates the card only for a potential client and advances it with segment and need' do
    fields({ 'segmento' => 'floricultura' }, 'f1')
    expect(card).to be_nil
    fields({ 'tipo_contato' => 'possivel_cliente' }, 'f2')
    expect(stage).to eq('Novo Lead')
    expect(card.custom_fields).to include('segmento' => 'floricultura', 'tipo_contato' => 'possivel_cliente')
    fields({ 'necessidade' => 'mais pedidos' }, 'f3')
    expect(stage).to eq('Qualificação')
  end

  it 'labels a supplier without putting it in the pipeline' do
    fields({ 'tipo_contato' => 'fornecedor' }, 'f1')
    expect(card).to be_nil
    expect(conversation.reload.label_list).to include('fornecedor')
  end

  it 'records a booking, advances the card, then reflects a cancellation' do
    run_command('meeting', key: 'm1', status: 'booked', slot: '2026-12-03T17:00:00Z')
    expect(stage).to eq('Reunião agendada')
    expect(conversation.reload.label_list).to include('reuniao-agendada')
    expect(notes).to include('Reunião agendada para 03/12/2026 às 14h00')
    run_command('meeting', key: 'm2', status: 'cancelled', slot: nil)
    expect(conversation.reload.label_list).not_to include('reuniao-agendada')
    expect(card.labels.map(&:to_s).join).not_to include('reuniao-agendada')
    expect(notes).to include('Reunião cancelada')
  end

  it 'records the booking even if the lead already wrote again or a human paused' do
    version = VetorialAgent::State.find_by!(conversation: conversation).version
    conversation.messages.create!(inbox: box, source: :imported, message_type: :outgoing, content: 'Assumi')
    run_command('meeting', key: 'm3', version: version, status: 'booked', slot: '2026-12-03T17:00:00Z')
    expect(stage).to eq('Reunião agendada')
  end

  it 'never pulls a card back and rejects an unknown status' do
    fields({ 'tipo_contato' => 'possivel_cliente' }, 'f1')
    card.move_to_stage(pipeline.pipeline_stages.find_by!(name: 'Proposta enviada'))
    run_command('meeting', key: 'm4', status: 'booked', slot: '2026-12-03T17:00:00Z')
    expect(stage).to eq('Proposta enviada')
    expect { run_command('meeting', key: 'm5', status: 'inventado', slot: nil) }.to raise_error(ArgumentError)
  end
end
