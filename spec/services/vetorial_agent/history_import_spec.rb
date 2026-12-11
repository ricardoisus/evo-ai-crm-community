require 'rails_helper'
require Rails.root.join('spec/support/vetorial_agent_rig')

RSpec.describe VetorialAgent::HistoryImport do
  include VetorialAgentRig

  let(:extra_activation) { { 'atendimento' => 'all', 'analista' => 'all', 'allowlist' => ['+15550000002'] } }
  let(:t0) { Time.zone.parse('2026-11-20 12:00:00').to_i }

  def record(id, from_me, message, at: t0, type: 'conversation')
    { 'key' => { 'id' => id, 'fromMe' => from_me, 'remoteJid' => '15550000002@s.whatsapp.net' },
      'messageType' => type, 'message' => message, 'messageTimestamp' => at }
  end

  def run(records, **)
    described_class.new(conversation, records).call(**)
  end

  it 'creates missing messages with the original time and direction, in order' do
    result = run([record('B', true, { 'conversation' => 'segunda' }, at: t0 + 60), record('A', false, { 'conversation' => 'primeira' }, at: t0)])
    expect(result.created).to eq(2)
    imported = conversation.messages.where(source_id: %w[A B]).reorder(:created_at)
    expect(imported.map(&:content)).to eq(%w[primeira segunda])
    expect(imported.map(&:message_type)).to eq(%w[incoming outgoing])
    expect(imported.first.created_at.to_i).to eq(t0)
    expect(imported.first).to be_imported
  end

  it 'is idempotent and skips ids already in the CRM' do
    existing = conversation.messages.where(private: false).count
    records = [record('A', false, { 'conversation' => 'oi' })]
    expect(run(records).created).to eq(1)
    again = run(records)
    expect(again.created).to eq(0)
    expect(again.existing).to eq(1)
    expect(conversation.messages.where(private: false).count).to eq(existing + 1)
  end

  it 'triggers nothing: no event, command, state change, activity, pause or job' do
    state = VetorialAgent::State.find_or_create_by!(conversation: conversation)
    before = [VetorialAgent::Event.count, VetorialAgent::Command.count, state.reload.attributes, conversation.reload.attributes]
    expect do
      run([record('A', true, { 'conversation' => 'equipe falou' }), record('B', false, { 'conversation' => 'contato falou' }, at: t0 + 5)])
    end.not_to have_enqueued_job
    expect([VetorialAgent::Event.count, VetorialAgent::Command.count, state.reload.attributes, conversation.reload.attributes]).to eq(before)
    expect(state).not_to be_paused
  end

  it 'keeps a team message from pausing the agent when imported, unlike a live one' do
    run([record('A', true, { 'conversation' => 'antiga' })])
    expect(VetorialAgent::State.find_by(conversation: conversation)).not_to be_paused
  end

  it 'turns buttons, lists, documents and audio into readable text and flags media' do
    run([
          record('1', false, { 'buttonsResponseMessage' => { 'selectedDisplayText' => 'Quero saber mais' } }, at: t0, type: 'buttonsResponseMessage'),
          record('2', true, { 'interactiveMessage' => { 'body' => { 'text' => 'Escolha uma opção' } } }, at: t0 + 1, type: 'interactiveMessage'),
          record('3', true, { 'documentMessage' => { 'fileName' => 'proposta.pdf' } }, at: t0 + 2, type: 'documentMessage'),
          record('4', false, { 'audioMessage' => {} }, at: t0 + 3, type: 'audioMessage'),
          record('5', false, { 'viewOnceMessage' => { 'message' => { 'imageMessage' => { 'caption' => 'foto' } } } }, at: t0 + 4,
                                                                                                                      type: 'viewOnceMessage')
        ])
    rows = conversation.messages.where(source_id: %w[1 2 3 4 5]).reorder(:created_at).to_a
    expect(rows.map(&:content)).to eq(['Quero saber mais', 'Escolha uma opção', '[documento: proposta.pdf]', '[áudio não importado]',
                                       '[imagem — foto]'])
    expect(rows.map { |m| m.content_attributes['media_unavailable'] }).to eq([nil, nil, true, true, true])
  end

  it 'ignores reactions, protocol messages and records with no text' do
    result = run([
                   record('r', false, { 'reactionMessage' => {} }, type: 'reactionMessage'),
                   record('p', false, { 'protocolMessage' => {} }, type: 'protocolMessage'),
                   record('u', false, { 'somethingNew' => {} }, type: 'unsupported')
                 ])
    expect(result.created).to eq(0)
    expect(result.empty).to eq(1)
  end

  it 'keeps provider order for messages in the same second' do
    run([record('a', true, { 'conversation' => 'um' }), record('b', true, { 'conversation' => 'dois' }),
         record('c', false, { 'conversation' => 'tres' })])
    expect(conversation.messages.where(source_id: %w[a b c]).reorder(created_at: :asc, id: :asc).map(&:content)).to eq(%w[um dois tres])
  end

  it 'simulates without writing' do
    result = run([record('A', false, { 'conversation' => 'oi' })], dry_run: true)
    expect(result.created).to eq(1)
    expect(conversation.messages.where(source_id: 'A')).to be_empty
  end

  it 'lists both Brazilian jids for a mobile number' do
    expect(described_class.jids('+5565999242251')).to eq(%w[5565999242251@s.whatsapp.net 556599242251@s.whatsapp.net])
  end

  # What the agent finally reads, through the real history endpoint code.
  it 'delivers imported and live messages to the agent in chronological order' do
    state = VetorialAgent::State.find_or_create_by!(conversation: conversation)
    run([record('old', true, { 'conversation' => 'mensagem antiga da equipe' }, at: t0)])
    ctl = Internal::VetorialAgentController.new
    ctl.instance_variable_set(:@conversation, conversation)
    ctl.define_singleton_method(:params) { ActionController::Parameters.new }
    page = ctl.send(:history_page).reverse
    expect(page.map(&:content)).to eq(['mensagem antiga da equipe', 'Oi'])
    expect(state.reload).not_to be_paused
  end
end
