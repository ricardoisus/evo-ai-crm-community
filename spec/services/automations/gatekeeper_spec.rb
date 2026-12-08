# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Gatekeeper do
  let(:instance_id) { LeadAutomations::CraAcquisition::INSTANCE_ID }
  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000001',
      provider_config: {
        'instance_name' => 'Synthetic', 'existing_instance_attached' => true, 'attachment_state' => 'active',
        'attached_instance_id' => instance_id, 'cra_qualification_since' => 1.minute.ago.iso8601,
        'automation_greeting_hashes' => [Digest::SHA256.hexdigest('Hello from business')]
      }
    )
  end
  let(:inbox) { Inbox.create!(name: 'Synthetic WA', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+5511999990001') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5511999990001') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }

  let(:ad_signal) do
    { 'source' => 'ctwa', 'tracking_click_verified' => true, 'provider_message_id' => 'entry-1',
      'inbox_id' => inbox.id, 'instance_id' => instance_id, 'occurred_at' => Time.current.iso8601 }
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
  end

  def build_automation(attrs = {})
    Automation.create!({
      name: 'Synthetic Ad', client: 'synthetic', inbox: inbox,
      trigger: { 'kind' => 'ad' }, typebot_public_id: 'typebot-1',
      priority: 100, status: 'active', activated_at: 1.hour.ago
    }.merge(attrs))
  end

  def incoming_message(attrs = {})
    conversation.messages.create!({
      inbox: inbox, content: 'Synthetic inquiry', message_type: :incoming,
      source_id: SecureRandom.hex, source: :imported
    }.merge(attrs))
  end

  def outgoing_message(attrs = {})
    conversation.messages.create!({
      inbox: inbox, content: 'Reply', message_type: :outgoing,
      source_id: SecureRandom.hex, source: :imported
    }.merge(attrs))
  end

  def observe(message, selection: nil)
    described_class.observe(message, selection: selection)
  end

  # --- Selection specs --------------------------------------------------------

  describe Automations::Selection do
    let(:token) { SecureRandom.hex(12) }
    let(:id) { "aut-#{token}-0" }

    it 'parses buttonsResponseMessage selectedButtonId' do
      raw = { message: { buttonsResponseMessage: { selectedButtonId: id } } }
      expect(described_class.parse(raw)).to eq(id)
    end

    it 'parses listResponseMessage singleSelectReply selectedRowId' do
      raw = { message: { listResponseMessage: { singleSelectReply: { selectedRowId: id } } } }
      expect(described_class.parse(raw)).to eq(id)
    end

    it 'parses templateButtonReplyMessage selectedId' do
      raw = { message: { templateButtonReplyMessage: { selectedId: id } } }
      expect(described_class.parse(raw)).to eq(id)
    end

    it 'parses interactiveResponseMessage nativeFlowResponse paramsJson id' do
      raw = { message: { interactiveResponseMessage: { nativeFlowResponseMessage: { paramsJson: { id: id }.to_json } } } }
      expect(described_class.parse(raw)).to eq(id)
    end

    it 'returns nil for a non-matching id' do
      raw = { message: { buttonsResponseMessage: { selectedButtonId: 'random-stuff' } } }
      expect(described_class.parse(raw)).to be_nil
    end

    it 'returns nil for a craq id' do
      craq_id = "craq-#{token}-militar"
      raw = { message: { buttonsResponseMessage: { selectedButtonId: craq_id } } }
      expect(described_class.parse(raw)).to be_nil
    end

    it 'returns nil when message is missing' do
      expect(described_class.parse({})).to be_nil
    end
  end

  # --- Ownership specs --------------------------------------------------------

  describe Automations::Ownership do
    it 'returns :human when conversation has an assignee' do
      user = User.create!(email: 'owner@example.com', name: 'Owner')
      conversation.update!(assignee: user)
      expect(described_class.for(conversation)).to eq(:human)
    end

    it 'returns :automation when an open AutomationSession exists' do
      automation = build_automation
      AutomationSession.create!(conversation: conversation, automation: automation, state: 'waiting',
                                token: SecureRandom.hex(12), expires_at: 1.day.from_now)
      expect(described_class.for(conversation)).to eq(:automation)
    end

    it 'returns :ai_agent when VetorialAgent::State exists and is not paused' do
      VetorialAgent::State.create!(conversation: conversation, version: 1, paused: false)
      expect(described_class.for(conversation)).to eq(:ai_agent)
    end

    it 'returns :none when nothing owns the conversation' do
      expect(described_class.for(conversation)).to eq(:none)
    end

    it 'returns :none when VetorialAgent::State is paused' do
      VetorialAgent::State.create!(conversation: conversation, version: 1, paused: true)
      expect(described_class.for(conversation)).to eq(:none)
    end

    it 'returns :human when session ended in human state' do
      automation = build_automation
      AutomationSession.create!(
        conversation: conversation, automation: automation, state: 'human',
        token: SecureRandom.hex(12), expires_at: 1.day.from_now
      )
      expect(described_class.for(conversation)).to eq(:human)
    end
  end

  # --- Gatekeeper specs -------------------------------------------------------

  describe '.observe' do
    it 'creates_a_session_for_an_ad_entry_in_an_active_automation' do
      automation = build_automation(trigger: { 'kind' => 'ad' })
      msg = incoming_message(source_id: 'entry-1', content_attributes: { 'lead_acquisition' => ad_signal })
      observe(msg)

      session = AutomationSession.sole
      expect(session).to have_attributes(
        automation_id: automation.id, conversation_id: conversation.id,
        state: 'pending', entry_message_id: msg.id
      )
      expect(session.token).to match(/\A[0-9a-f]{24}\z/)
      expect(session.expires_at).to be_within(5.seconds).of(Time.current + automation.expiry_seconds)
    end

    it 'ignores_a_draft_automation' do
      build_automation(status: 'draft', activated_at: nil)
      msg = incoming_message(source_id: 'entry-1', content_attributes: { 'lead_acquisition' => ad_signal })
      observe(msg)
      expect(AutomationSession.count).to eq(0)
    end

    it 'test_number_skips_the_ad_trigger_and_beats_the_active_one' do
      active = build_automation(trigger: { 'kind' => 'ad' }, priority: 1)
      test_auto = build_automation(
        name: 'Test auto', trigger: { 'kind' => 'ad' }, status: 'test',
        test_numbers: ['+55 11 99999-0001'], priority: 999
      )

      msg = incoming_message # no ad signal
      observe(msg)

      session = AutomationSession.sole
      expect(session.automation_id).to eq(test_auto.id)
      expect(active.automation_sessions.count).to eq(0)
    end

    it 'lowest_priority_number_wins' do
      high = build_automation(name: 'High', priority: 10, trigger: { 'kind' => 'first_message' })
      _low = build_automation(name: 'Low', priority: 50, trigger: { 'kind' => 'first_message' })

      msg = incoming_message
      observe(msg)

      expect(AutomationSession.sole.automation_id).to eq(high.id)
    end

    it 'does_nothing_when_a_cra_qualification_session_exists' do
      build_automation(trigger: { 'kind' => 'first_message' })
      CraQualificationSession.create!(conversation: conversation, state: 'pending', step: 'welcome',
                                      token: SecureRandom.hex(12), expires_at: 1.day.from_now)
      msg = incoming_message
      observe(msg)
      expect(AutomationSession.count).to eq(0)
    end

    it 'a_valid_tap_advances_once_even_if_delivered_twice' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      token = session.token
      option_id = "aut-#{token}-1"
      session.update!(
        state: 'waiting',
        options: [
          { 'id' => '0', 'title' => 'Opcao A', 'typebot_id' => 'tb-a' },
          { 'id' => '1', 'title' => 'Opcao B', 'typebot_id' => 'tb-b' }
        ]
      )

      tap_msg = incoming_message(source_id: 'tap-delivery')
      observe(tap_msg, selection: option_id)
      session.reload

      expect(session.state).to eq('pending')
      expect(session.answers.last).to include('answer' => 'Opcao B', 'typebot_id' => 'tb-b', 'sent' => false)
      old_token = session.token
      expect(old_token).not_to eq(token)

      # Second delivery of the same tap with the OLD token is now stale
      tap_msg2 = incoming_message(source_id: 'tap-delivery-2')
      observe(tap_msg2, selection: option_id)
      session.reload
      expect(session.answers.size).to eq(1) # still one answer
      expect(session.token).to eq(old_token) # token unchanged
    end

    it 'a_stale_token_is_ignored' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      stale_token = SecureRandom.hex(12) # not the session's token
      stale_id = "aut-#{stale_token}-0"
      session.update!(
        state: 'waiting',
        options: [{ 'id' => '0', 'title' => 'Opcao A', 'typebot_id' => 'tb-a' }]
      )

      tap_msg = incoming_message
      observe(tap_msg, selection: stale_id)
      session.reload
      expect(session.state).to eq('waiting')
      expect(session.answers).to be_empty
    end

    it 'typed_text_sets_typed_at_once_and_is_not_forwarded' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      session.update!(
        state: 'waiting',
        options: [{ 'id' => '0', 'title' => 'Opcao A', 'typebot_id' => 'tb-a' }]
      )

      text_msg = incoming_message(content: 'I typed this')
      observe(text_msg)
      session.reload
      expect(session.typed_at).to be_present
      expect(session.state).to eq('waiting') # state unchanged

      first_typed = session.typed_at
      text_msg2 = incoming_message(content: 'More text')
      observe(text_msg2)
      session.reload
      expect(session.typed_at).to eq(first_typed) # unchanged
    end

    it 'human_outgoing_message_ends_the_session' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      human_msg = outgoing_message
      observe(human_msg)
      session.reload
      expect(session.state).to eq('human')
    end

    it 'business_greeting_hash_does_not_end_the_session' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      greeting = outgoing_message(content: 'Hello from business')
      observe(greeting)
      session.reload
      expect(session.state).not_to eq('human')
    end

    it 'expired_session_becomes_human' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      session.update_columns(expires_at: 1.minute.ago) # rubocop:disable Rails/SkipsModelValidations

      text_msg = incoming_message(content: 'Late message')
      observe(text_msg)
      session.reload
      expect(session.state).to eq('human')
    end

    it 'keyword_trigger_ignores_case_and_accents' do
      automation = build_automation(
        trigger: { 'kind' => 'keyword', 'keywords' => ['revisão'] },
        priority: 1
      )
      msg = incoming_message(content: 'Quero fazer a REVISAO do meu benefício')
      observe(msg)

      session = AutomationSession.sole
      expect(session.automation_id).to eq(automation.id)
    end

    it 'does not create a session when conversation has an assignee' do
      user = User.create!(email: 'assigned@example.com', name: 'Assigned')
      conversation.update!(assignee: user)
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)
      expect(AutomationSession.count).to eq(0)
    end

    it 'does not create a session when conversation is not open' do
      conversation.update!(status: :resolved)
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)
      expect(AutomationSession.count).to eq(0)
    end

    it 'does not create a session when conversation was created before activated_at' do
      build_automation(trigger: { 'kind' => 'first_message' }, activated_at: 1.second.from_now)
      msg = incoming_message
      observe(msg)
      expect(AutomationSession.count).to eq(0)
    end

    it 'assignee_set_without_message_ends_the_session' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      user = User.create!(email: 'assignee-mid@example.com', name: 'Mid Assignee')
      conversation.update!(assignee: user)

      # Next incoming message should end the session even though no outgoing human message was sent
      next_msg = incoming_message(content: 'Follow up')
      observe(next_msg)
      session.reload
      expect(session.state).to eq('human')
    end

    it 'cra_session_guard_is_evaluated_after_lock' do
      build_automation(trigger: { 'kind' => 'first_message' })

      # Simulate: CRA session does not exist at the cheap early-out but is created
      # before the lock is acquired. We verify the guard runs inside the transaction
      # by stubbing CraQualificationSession.exists? to return false first (early out),
      # then true (inside the transaction after lock).
      call_count = 0
      allow(CraQualificationSession).to receive(:exists?).and_wrap_original do |method, *args, **kwargs|
        call_count += 1
        call_count == 1 ? false : method.call(*args, **kwargs)
      end

      # Create the CRA session so the second exists? call returns true
      CraQualificationSession.create!(
        conversation: conversation, state: 'pending', step: 'welcome',
        token: SecureRandom.hex(12), expires_at: 1.day.from_now
      )

      msg = incoming_message
      observe(msg)

      # The gatekeeper should NOT have created an automation session because the
      # check inside the transaction (after lock) sees the CRA session.
      expect(AutomationSession.count).to eq(0)
      expect(call_count).to be >= 2
    end

    it 'automation message does not end the session' do
      build_automation(trigger: { 'kind' => 'first_message' })
      msg = incoming_message
      observe(msg)

      session = AutomationSession.sole
      auto_msg = outgoing_message(content_attributes: { 'automation' => true })
      observe(auto_msg)
      session.reload
      expect(session.state).not_to eq('human')
    end
  end
end
