# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Delivery do
  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000001',
      provider_config: {
        'instance_name' => 'Synthetic', 'existing_instance_attached' => true, 'attachment_state' => 'active',
        'attached_instance_id' => 'test', 'cra_qualification_since' => 1.minute.ago.iso8601
      }
    )
  end
  let(:inbox) { Inbox.create!(name: 'Synthetic WA', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+5511999990001') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5511999990001') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:automation) do
    Automation.create!(
      name: 'Synthetic', client: 'synthetic', inbox: inbox,
      trigger: { 'kind' => 'ad' }, typebot_public_id: 'typebot-pub-1',
      priority: 100, status: 'active', activated_at: 1.hour.ago,
      actions: {
        'qualificado' => [{ 'type' => 'add_labels', 'labels' => ['vip'] }],
        'nao_qualificado' => [{ 'type' => 'add_labels', 'labels' => ['cold'] }],
        'humano' => [{ 'type' => 'handoff_human' }]
      }
    )
  end
  let(:typebot_client) { instance_double(Automations::Typebot::Client) }
  let(:channel_adapter) { instance_double(Automations::Channels::Whatsapp) }

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
    allow(Automations::Typebot::Client).to receive(:new).and_return(typebot_client)
    allow(Automations::Channels::Whatsapp).to receive(:new).with(conversation).and_return(channel_adapter)
  end

  def build_session(attrs = {})
    AutomationSession.create!({
      conversation: conversation, automation: automation, state: 'pending',
      token: SecureRandom.hex(12), expires_at: 1.day.from_now, answers: []
    }.merge(attrs))
  end

  def step(session_id: 'tb-sess-1', texts: ['Olá!', 'Escolha:'], commands: [], options: nil, raw_input_type: nil)
    Automations::Typebot::Client::Step.new(session_id, texts, commands, options, raw_input_type)
  end

  # -------------------------------------------------------------------------
  # Required example names
  # -------------------------------------------------------------------------

  it 'starts_typebot_and_sends_the_first_question' do
    session = build_session

    typebot_options = [{ 'typebot_id' => 'opt-1', 'title' => 'Militar' }, { 'typebot_id' => 'opt-2', 'title' => 'Civil' }]
    typebot_step = step(texts: ['Bem-vindo!', 'Escolha seu perfil:'], options: typebot_options)
    allow(typebot_client).to receive(:start).with('typebot-pub-1').and_return(typebot_step)
    allow(channel_adapter).to receive(:send_text).with('Bem-vindo!').and_return('txt-id-1')
    allow(channel_adapter).to receive(:send_choice).and_return('choice-id-1')

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('waiting')
    expect(session.typebot_session_id).to eq('tb-sess-1')
    expect(session.options).to be_an(Array)
    expect(session.options.size).to eq(2)
    # Options must include the aut-<token>-<index> id for the channel
    expect(session.options.first['id']).to match(/\Aaut-[0-9a-f]{24}-0\z/)
    expect(session.provider_id).to eq('choice-id-1')
    # The question (last text) is sent as send_choice, earlier texts as send_text
    expect(channel_adapter).to have_received(:send_text).with('Bem-vindo!').once
    expect(channel_adapter).to have_received(:send_choice).once
  end

  it 'typebot_unavailable_hands_off_to_human' do
    session = build_session

    allow(typebot_client).to receive(:start).and_raise(Automations::Typebot::Unavailable, 'down')

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('human')
    expect(session.result).to eq('handoff:typebot_unavailable')
  end

  it 'an_ambiguous_send_is_not_repeated' do
    session = build_session

    typebot_step = step(texts: ['Escolha:'], options: [{ 'typebot_id' => 'o1', 'title' => 'A' }])
    allow(typebot_client).to receive(:start).with('typebot-pub-1').and_return(typebot_step)
    # send_choice returns nil — uncertain delivery
    allow(channel_adapter).to receive(:send_choice).and_return(nil)

    described_class.new(session).call
    session.reload
    expect(session.state).to eq('inflight')

    # Second call: must NOT send again (state is inflight, not stale yet)
    expect(channel_adapter).to have_received(:send_choice).once

    # Simulate a fresh Delivery call on the same session (as SweepJob would)
    allow(Automations::Channels::Whatsapp).to receive(:new).with(conversation).and_return(channel_adapter)
    described_class.new(session.reload).call

    expect(channel_adapter).to have_received(:send_choice).once # still just the one call
    expect(session.reload.state).to eq('inflight')
  end

  it 'end_of_flow_runs_the_actions_for_the_result' do
    session = build_session(typebot_session_id: 'tb-sess-1')
    # Simulate a pending tap that continues the typebot to end of flow
    session.update!(
      answers: [{ 'answer' => 'Militar', 'typebot_id' => 'opt-1', 'sent' => false }],
      state: 'pending'
    )

    end_step = step(texts: ['Obrigado!'], commands: [[:result, 'qualificado']], options: nil)
    allow(typebot_client).to receive(:continue).with('tb-sess-1', 'Militar').and_return(end_step)
    allow(channel_adapter).to receive(:send_text).with('Obrigado!').and_return('txt-end-1')

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('done')
    expect(session.result).to eq('qualificado')
    # The answer entry should be marked as sent
    expect(session.answers.last['sent']).to be(true)
  end

  it 'unknown_command_hands_off_to_human' do
    session = build_session(typebot_session_id: 'tb-sess-1')
    session.update!(
      answers: [{ 'answer' => 'X', 'typebot_id' => 'opt-1', 'sent' => false }],
      state: 'pending'
    )

    bad_step = step(texts: ['Hmm'], commands: [[:unknown]], options: nil)
    allow(typebot_client).to receive(:continue).with('tb-sess-1', 'X').and_return(bad_step)
    allow(channel_adapter).to receive(:send_text).and_return('txt-unk-1')

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('human')
    expect(session.result).to eq('humano')
  end

  it 'wait_expiry_hands_off' do
    session = build_session(state: 'waiting', typed_at: 15.minutes.ago)
    # wait_seconds defaults to 600 (10 minutes), so 15 minutes ago is expired

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('human')
    expect(session.result).to eq('handoff:wait_timeout')
  end

  it 'invalid_options_hand_off_and_the_session_is_human' do
    session = build_session

    # Options that fail validation (e.g., title too long)
    bad_options = [{ 'typebot_id' => 'o1', 'title' => 'A' * 200 }]
    typebot_step = step(texts: ['Pick:'], options: bad_options)
    allow(typebot_client).to receive(:start).with('typebot-pub-1').and_return(typebot_step)

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('human')
  end

  it 'a_pending_tap_continues_the_typebot_and_marks_the_reply_sent' do
    session = build_session(typebot_session_id: 'tb-sess-1')
    session.update!(
      answers: [{ 'answer' => 'Civil', 'typebot_id' => 'opt-2', 'sent' => false }],
      state: 'pending'
    )

    next_options = [{ 'typebot_id' => 'o3', 'title' => 'Sim' }, { 'typebot_id' => 'o4', 'title' => 'Não' }]
    next_step = step(texts: ['Próxima pergunta:'], options: next_options)
    allow(typebot_client).to receive(:continue).with('tb-sess-1', 'Civil').and_return(next_step)
    allow(channel_adapter).to receive(:send_choice).and_return('choice-next-1')

    described_class.new(session).call

    session.reload
    expect(session.answers.last['sent']).to be(true)
    expect(session.state).to eq('waiting')
    expect(session.options).to be_an(Array)
    expect(session.options.size).to eq(2)
  end

  it 'inflight_older_than_two_minutes_hands_off_without_resending' do
    session = build_session(state: 'inflight')
    session.update_columns(updated_at: 3.minutes.ago)

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('human')
    expect(session.result).to eq('handoff:inflight_timeout')
    # Must not have sent anything
    expect(channel_adapter).not_to have_received(:send_text) if channel_adapter.respond_to?(:have_received)
  end

  # -------------------------------------------------------------------------
  # Additional edge-case specs
  # -------------------------------------------------------------------------

  it 'does not act on a done session' do
    session = build_session(state: 'done', result: 'qualificado')
    described_class.new(session).call
    expect(session.reload.state).to eq('done')
  end

  it 'does not act on a human session' do
    session = build_session(state: 'human')
    described_class.new(session).call
    expect(session.reload.state).to eq('human')
  end

  it 'hands off when the session is expired' do
    session = build_session(state: 'waiting', expires_at: 1.minute.ago)
    described_class.new(session).call

    session.reload
    expect(session.state).to eq('human')
    expect(session.result).to eq('handoff:expired')
  end

  it 'hands off for an unsupported channel type' do
    session = build_session

    allow(typebot_client).to receive(:start).with('typebot-pub-1').and_return(
      step(texts: ['Hi'], options: [{ 'typebot_id' => 'o1', 'title' => 'A' }])
    )
    # Stub the inbox to return an unsupported channel type at the point
    # where Delivery builds the channel adapter (after the Typebot call).
    allow(conversation.inbox).to receive(:channel_type).and_return('Channel::Email')

    described_class.new(session).call
    session.reload
    expect(session.state).to eq('human')
  end

  # -------------------------------------------------------------------------
  # Finding-1: claim must be committed before HTTP calls
  # -------------------------------------------------------------------------

  it 'crash_after_typebot_call_does_not_re_continue_on_next_sweep' do
    session = build_session(typebot_session_id: 'tb-sess-1')
    session.update!(
      answers: [{ 'answer' => 'Militar', 'typebot_id' => 'opt-1', 'sent' => false }],
      state: 'pending'
    )

    # First call: Typebot continue succeeds, but the channel send raises.
    continue_step = step(texts: ['Next:'], options: [{ 'typebot_id' => 'o1', 'title' => 'A' }])
    allow(typebot_client).to receive(:continue).with('tb-sess-1', 'Militar').and_return(continue_step)
    allow(channel_adapter).to receive(:send_choice).and_raise(RuntimeError, 'network down')

    described_class.new(session).call

    session.reload
    # The answer must be marked 'sent' so the next sweep does NOT re-continue
    # the Typebot (which would advance it a second time for the same answer).
    expect(session.answers.last['sent']).to be(true)
    # The session should be inflight (the claim was committed before the send).
    expect(session.state).to eq('inflight')

    # Second call: must NOT call typebot_client.continue again.
    # The continue was called once during the first call; a second continue
    # would mean the same answer is being sent twice. We use a counter.
    continue_count = 0
    allow(typebot_client).to receive(:continue) { continue_count += 1; continue_step }
    described_class.new(session.reload).call
    expect(continue_count).to eq(0)
  end

  it 'typebot_session_id_survives_a_send_crash_proving_the_claim_committed' do
    session = build_session
    expect(session.typebot_session_id).to be_nil

    typebot_step = step(session_id: 'tb-new-99', texts: ['Escolha:'], options: [{ 'typebot_id' => 'o1', 'title' => 'A' }])
    allow(typebot_client).to receive(:start).with('typebot-pub-1').and_return(typebot_step)
    allow(channel_adapter).to receive(:send_choice).and_raise(RuntimeError, 'boom')

    described_class.new(session).call

    session.reload
    # The typebot_session_id must survive the crash because it was committed
    # in the claim transaction before the send. Without the split, the
    # single wrapping transaction rolls back and typebot_session_id is lost,
    # so the next sweep calls start() again (double advance + resent balloons).
    expect(session.typebot_session_id).to eq('tb-new-99')
    expect(session.state).to eq('inflight')
  end

  # -------------------------------------------------------------------------
  # Finding-3: echo after ambiguous send_choice must not end the session
  # -------------------------------------------------------------------------

  it 'echo_after_ambiguous_send_choice_does_not_end_the_session' do
    session = build_session

    typebot_step = step(texts: ['Escolha:'], options: [{ 'typebot_id' => 'o1', 'title' => 'A' }])
    allow(typebot_client).to receive(:start).with('typebot-pub-1').and_return(typebot_step)

    # Use the real WhatsApp adapter (not the double) so the Message record is
    # actually created with content_attributes['automation'] = true.
    allow(Automations::Channels::Whatsapp).to receive(:new).and_call_original
    # Provider returns nil on send_choice — ambiguous delivery
    allow(provider).to receive(:send_choice).and_return(nil)
    allow(provider).to receive(:send_message).and_return(nil)

    described_class.new(session).call
    session.reload
    expect(session.state).to eq('inflight')

    # The outgoing Message record must exist with content_attributes['automation']
    # so when the Evolution echo arrives, the Gatekeeper treats it as automation
    # (not human) and does not end the session.
    outgoing = conversation.messages.where(message_type: :outgoing).last
    expect(outgoing).to be_present
    expect(outgoing.content_attributes['automation']).to be(true)

    # Simulate the echo arriving: Gatekeeper must NOT treat it as human
    expect(Automations::Gatekeeper.send(:automation_message?, outgoing)).to be(true)
  end

  # -------------------------------------------------------------------------
  # Finding-4: Instagram NotImplementedError leaves session inflight
  # -------------------------------------------------------------------------

  it 'instagram_not_implemented_leaves_session_inflight_not_pending' do
    session = build_session

    typebot_step = step(texts: ['Texto antes', 'Escolha:'], options: [{ 'typebot_id' => 'o1', 'title' => 'A' }])
    allow(typebot_client).to receive(:start).with('typebot-pub-1').and_return(typebot_step)

    # Simulate Instagram adapter: send_text works, send_choice raises
    ig_adapter = instance_double(Automations::Channels::Instagram)
    allow(Automations::Channels::Whatsapp).to receive(:new).and_return(ig_adapter)
    allow(ig_adapter).to receive(:send_text).with('Texto antes').and_return('ig-txt-1')
    allow(ig_adapter).to receive(:send_choice).and_raise(NotImplementedError, 'Task 8')

    described_class.new(session).call

    session.reload
    # Must be inflight (from the send_choice claim), not pending (which would
    # cause SweepJob to re-send text balloons). The 2-minute inflight rule
    # will hand it off.
    expect(session.state).to eq('inflight')
  end

  it 'actions returning human sets session to human with result stored' do
    session = build_session(typebot_session_id: 'tb-sess-1')
    session.update!(
      answers: [{ 'answer' => 'X', 'typebot_id' => 'opt-1', 'sent' => false }],
      state: 'pending'
    )

    end_step = step(texts: ['Bye'], commands: [[:human]], options: nil)
    allow(typebot_client).to receive(:continue).with('tb-sess-1', 'X').and_return(end_step)
    allow(channel_adapter).to receive(:send_text).with('Bye').and_return('txt-h-1')

    described_class.new(session).call

    session.reload
    expect(session.state).to eq('human')
    expect(session.result).to eq('humano')
  end
end
