require 'rails_helper'

RSpec.describe CraQualification::Flow do
  let(:instance_id) { LeadAutomations::CraAcquisition::INSTANCE_ID }
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001', provider_config: {
      'instance_name' => 'CRA', 'existing_instance_attached' => true, 'attachment_state' => 'active',
      'attached_instance_id' => instance_id, 'cra_qualification_since' => 1.minute.ago.iso8601
    })
  end
  let(:box) { Inbox.create!(name: 'CRA synthetic', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+15550000002') }
  let(:contact_inbox) { ContactInbox.create!(inbox: box, contact: contact, source_id: '15550000002') }
  let(:conversation) { Conversation.create!(inbox: box, contact: contact, contact_inbox: contact_inbox) }
  let(:signal) do
    { 'source' => 'ctwa', 'tracking_click_verified' => true, 'provider_message_id' => 'entry',
      'inbox_id' => box.id, 'instance_id' => instance_id, 'ctwa_clid' => 'synthetic_click', 'occurred_at' => Time.current.iso8601 }
  end
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:user) { User.create!(email: 'cra-stage@example.com', name: 'Synthetic Operator') }
  let(:pipeline) { Pipeline.create!(name: 'Synthetic CRA', created_by: user) }
  let(:initial) { pipeline.pipeline_stages.create!(name: 'Entrada', position: 1) }
  let(:target) { pipeline.pipeline_stages.create!(name: 'Pré-Qualificado', position: 2) }

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
    allow(provider).to receive(:send_cra_qualification) { |_, step, _| "provider-#{step}" }
  end

  def entry(attribution = signal)
    message = conversation.messages.create!(inbox: box, content: 'Synthetic inquiry', message_type: :incoming,
                                             source_id: 'entry', content_attributes: { 'lead_acquisition' => attribution })
    described_class.observe(message, selection: nil)
    message
  end

  def choose(session, answer, format:, token: session.token)
    id = "craq-#{token}-#{answer}"
    body = if format == :list
             { listResponseMessage: { singleSelectReply: { selectedRowId: id } } }
           else
             { interactiveResponseMessage: { nativeFlowResponseMessage: { paramsJson: { id: id }.to_json } } }
           end
    message = conversation.messages.create!(inbox: box, content: CraQualification::Interaction.label(id), message_type: :incoming,
                                             source_id: SecureRandom.hex)
    selected = CraQualification::Interaction.selection(message: body)
    2.times { described_class.observe(message, selection: selected) }
    session.reload
  end

  def sweep
    CraQualification::SweepJob.perform_now
  end

  describe 'pausing entries for an automation' do
    before { described_class.pause_entries!(channel) }

    it 'a_paused_triage_never_opens_a_new_session' do
      entry
      expect(CraQualificationSession.count).to eq(0)
    end

    it 'pausing_entries_does_not_hand_off_open_cra_sessions' do
      described_class.resume_entries!(channel)
      entry
      session = CraQualificationSession.last
      described_class.pause_entries!(channel)
      sweep
      expect(session.reload.state).not_to eq('human')
      session.update!(state: 'waiting', step: 'profile')
      choose(session, 'militar', format: :list)
      expect(session.reload.step).to eq('military_status')
    end

    it 'resume_reopens_entries' do
      described_class.resume_entries!(channel)
      entry
      expect(CraQualificationSession.count).to eq(1)
    end

    it 'triage_and_automation_never_both_open_on_one_conversation' do
      described_class.resume_entries!(channel)
      automation = Automation.create!(name: 'A', inbox: box, trigger: { 'kind' => 'ad' }, typebot_public_id: 'p',
                                      actions: { 'humano' => [{ 'type' => 'handoff_human' }] })
      AutomationSession.create!(conversation: conversation, automation: automation, state: 'waiting',
                                token: SecureRandom.hex(12), expires_at: 1.day.from_now)
      entry
      expect(CraQualificationSession.count).to eq(0)
    end
  end

  it 'greets before the first question' do
    entry
    sweep
    expect(provider).to have_received(:send_cra_qualification).with(anything, 'welcome', anything).once.ordered
    expect(provider).to have_received(:send_cra_qualification).with(anything, 'profile', anything).once.ordered
    expect(CraQualificationSession.sole).to have_attributes(step: 'profile', state: 'waiting', provider_id: 'provider-profile')
    expect(conversation.messages.outgoing.order(:created_at).pluck(:content))
      .to eq([CraQualification::Interaction::WELCOME, CraQualification::Interaction::PROFILE])
  end

  it 'holds the first question while the greeting is not acknowledged' do
    allow(provider).to receive(:send_cra_qualification).and_return(nil)
    entry
    sweep
    expect(CraQualificationSession.sole).to have_attributes(step: 'welcome', state: 'inflight')
    expect(provider).to have_received(:send_cra_qualification).once
  end

  it 'starts for an ad entry that arrives without the ad referral' do
    entry(signal.except('ctwa_clid', 'tracking_click_verified').merge('source' => 'none', 'tracking_ad_entry' => true))
    expect(CraQualificationSession.sole).to have_attributes(step: 'welcome', state: 'pending')
  end

  it 'keeps bio, unknown and website outside the workflow even if a later message carries an ad signal' do
    message = entry({})
    [{ 'source' => 'none' }, { 'source' => 'website' }, signal].each do |source|
      next_message = conversation.messages.create!(inbox: box, content: 'Synthetic follow-up', message_type: :incoming,
                                                    source_id: SecureRandom.hex,
                                                    content_attributes: { 'lead_acquisition' => source.merge('provider_message_id' => 'entry') })
      described_class.observe(next_message, selection: nil)
    end
    expect(message).to be_persisted
    expect(CraQualificationSession.count).to eq(0)
  end

  it 'starts for an ad referral without a click ID and keeps a qualified answer to be moved' do
    entry(signal.except('ctwa_clid', 'tracking_click_verified').merge('source' => 'none', 'tracking_ad_referral' => true))
    sweep
    session = CraQualificationSession.sole
    expect(session).to have_attributes(step: 'profile', state: 'waiting')
    choose(session, 'pensionista', format: :list)
    sweep
    choose(session.reload, 'com', format: :native)
    2.times { sweep }
    expect(session.reload).to have_attributes(step: 'closing', qualified: true)
    expect(provider).to have_received(:send_cra_qualification).with(anything, 'closing', anything).once
    expect(WhatsappTrackingDelivery.count).to eq(0)
  end

  %w[pensionista aposentado].zip(%w[sem nenhum]).each do |profile, diagnosis|
    it "accepts #{profile}, accepts #{diagnosis} only for the current question and closes once" do
      entry
      session = CraQualificationSession.sole
      sweep
      old_token = session.reload.token
      choose(session, profile, format: :list)
      sweep
      session.reload
      choose(session, diagnosis, format: :native, token: old_token)
      expect(session.state).to eq('waiting')
      choose(session, diagnosis, format: :native)
      sweep
      expect(session.reload).to have_attributes(state: diagnosis == 'nenhum' ? 'done' : 'move', qualified: diagnosis != 'nenhum')
      expect(provider).to have_received(:send_cra_qualification).with(anything, 'closing', anything).once
      expect(session.reload.qualified).to eq(diagnosis != 'nenhum')
      expect(conversation.reload).to be_open
    end
  end

  %w[ativa outra].product(%w[com sem nenhum]).each do |profile, diagnosis|
    it "asks #{profile} about health and closes #{diagnosis} without qualifying" do
      entry
      sweep
      choose(CraQualificationSession.sole, profile, format: :list)
      sweep
      expect(CraQualificationSession.sole).to have_attributes(step: 'info_diagnosis', state: 'waiting')
      choose(CraQualificationSession.sole, diagnosis, format: :native)
      sweep
      expect(CraQualificationSession.sole).to have_attributes(step: 'closing', state: 'done', qualified: false)
      expect(provider).to have_received(:send_cra_qualification).with(anything, 'info_diagnosis', anything).once
      expect(WhatsappTrackingDelivery.count).to eq(0)
    end
  end

  it 'asks the reserve about health and closes without qualification' do
    entry
    sweep
    session = CraQualificationSession.sole
    choose(session, 'militar', format: :list)
    sweep
    expect(session.reload).to have_attributes(step: 'military_status', state: 'waiting', qualified: false)
    endpoint, payload = CraQualification::Interaction.request(session.step, session.token)
    expect(endpoint).to eq('sendButtons')
    expect(payload.fetch(:title)).to eq('Você está na reserva ou na reforma?')
    expect(payload.fetch(:buttons).pluck(:displayText)).to eq(['Na reserva', 'Na reforma'])
    choose(session, 'com', format: :native)
    expect(session.step).to eq('military_status')
    choose(session, 'reserva', format: :native)
    sweep
    expect(session.reload).to have_attributes(step: 'info_diagnosis', state: 'waiting')
    _, payload = CraQualification::Interaction.request(session.step, session.token)
    expect(payload.fetch(:title)).to eq(CraQualification::Interaction::DIAGNOSIS)
    expect(conversation.messages.outgoing.where(content: CraQualification::Interaction::DIAGNOSIS).count).to eq(1)
    choose(session, 'com', format: :native)
    sweep
    expect(session.reload).to have_attributes(step: 'closing', state: 'done', qualified: false)
    expect(WhatsappTrackingDelivery.count).to eq(0)
  end

  it 'asks for military status when a pre-deploy military session answers its diagnosis' do
    entry
    sweep
    session = CraQualificationSession.sole
    choose(session, 'militar', format: :list)
    session.update!(step: 'diagnosis')
    sweep
    choose(session, 'com', format: :native)
    expect(session).to have_attributes(step: 'military_status', state: 'pending', qualified: false)
  end

  it 'stops on a reply by the team on the phone' do
    entry
    sweep
    session = CraQualificationSession.sole
    human = conversation.messages.create!(inbox: box, content: 'Human reply', message_type: :outgoing, source_id: 'human-1')
    described_class.observe(human, selection: nil)
    choose(session, 'militar', format: :list)
    expect(session.reload.state).to eq('human')
  end

  it 'never retries an ambiguous send and releases the session after its reconciliation window' do
    allow(provider).to receive(:send_cra_qualification).and_return(nil)
    entry
    sweep
    session = CraQualificationSession.sole
    expect(session.state).to eq('inflight')
    session.update_columns(updated_at: 3.minutes.ago)
    sweep
    expect(session.reload.state).to eq('human')
    expect(provider).to have_received(:send_cra_qualification).once
  end

  describe 'a qualified ad lead without a click ID' do
    let(:rule) do
      instance_double(LeadAutomationRule, active?: true, pipeline_id: pipeline.id, pipeline_stage_id: initial.id,
                                          owner_id: nil, label_ids: [], title_template: 'Lead {{contact_name}}')
    end
    let(:site_destination) do
      WhatsappTrackingDestination.create!(inbox: box, name: 'Synthetic Website',
                                          dataset_id: WhatsappTracking::CraConversion::WEBSITE_DATASET,
                                          credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
    end
    let(:no_click) { signal.except('ctwa_clid', 'tracking_click_verified').merge('source' => 'none') }
    let(:referral) { no_click.merge('tracking_ad_referral' => true, 'source_id' => '123456') }
    let(:ad_entry) { no_click.merge('tracking_ad_entry' => true) }

    before do
      target
      allow(WhatsappTracking::DeliveryMode).to receive_messages(capture_inbox_ids: [box.id], production_inbox_ids: [box.id])
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('WHATSAPP_TRACKING_CRA_DEDUP_SECRET').and_return('synthetic-dedup-secret')
      allow(LeadAutomations::CraAcquisition).to receive(:rule_for).with(box).and_return(rule)
      [['QualifiedLead', 'chat'], ['MQL', 'website']].each do |event_name, origin|
        WhatsappTrackingRule.create!(inbox: box, name: event_name, draft: {
          'trigger' => 'stage_entered', 'event_name' => event_name, 'frequency' => 'contact', 'mode' => 'production',
          'destination_id' => site_destination.id, 'filters' => { 'stage_id' => target.id, 'origin' => origin }
        }).publish!
      end
    end

    def answer(profile, diagnosis)
      sweep
      choose(CraQualificationSession.sole, profile, format: :list)
      sweep
      choose(CraQualificationSession.sole, diagnosis, format: :native) if diagnosis
      3.times { sweep }
    end

    def cards
      PipelineItem.where(pipeline_id: pipeline.id)
    end

    def events
      WhatsappTrackingDelivery.all.map { |row| row.event.values_at('event_name', 'action_source') }
    end

    def card_in(stage)
      PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, primary_contact: contact, contact: contact)
    end

    %i[referral ad_entry].each do |kind|
      it "creates the card in Pré-Qualificado and reports MQL once (#{kind})" do
        entry(send(kind))
        answer('pensionista', 'com')
        expect(cards.sole).to have_attributes(pipeline_stage_id: target.id, primary_contact_id: contact.id)
        expect(cards.sole.deal_conversations.map(&:conversation_id)).to eq([conversation.id])
        expect(events).to contain_exactly(%w[QualifiedLead chat], %w[MQL system_generated])
        expect(WhatsappTrackingDelivery.all.map { |row| row.event['user_data'].keys }.flatten).not_to include('ctwa_clid')
        expect(CraQualificationSession.sole.state).to eq('done')
      end
    end

    it 'moves the card that is still in the entry stage instead of creating another' do
      card = card_in(initial)
      entry(ad_entry)
      answer('pensionista', 'sem')
      expect(cards.sole).to have_attributes(id: card.id, pipeline_stage_id: target.id)
      expect(events.map(&:first)).to contain_exactly('QualifiedLead', 'MQL')
    end

    it 'reports the contact once when the card is already in Pré-Qualificado' do
      card_in(target)
      entry(ad_entry)
      answer('pensionista', 'com')
      expect(events.map(&:first)).to contain_exactly('QualifiedLead', 'MQL')
      expect(CraQualificationSession.sole.state).to eq('done')
    end

    it 'keeps the stage chosen by the team' do
      later = pipeline.pipeline_stages.create!(name: 'Proposta', position: 3)
      card = card_in(later)
      entry(ad_entry)
      answer('pensionista', 'com')
      expect(cards.sole).to have_attributes(id: card.id, pipeline_stage_id: later.id)
      expect(events).to be_empty
      expect(CraQualificationSession.sole.state).to eq('human')
    end

    it 'creates no card and no event for a lead that does not qualify' do
      entry(ad_entry)
      answer('pensionista', 'nenhum')
      expect(cards).to be_empty
      expect(events).to be_empty
    end

    it 'waits for the acquisition card while a click lead is still being projected' do
      LeadAcquisitionScopeEvent.create!(scope_key: 'client:cra', contact_id: contact.id, source: 'ctwa', source_key: 'pending-click',
                                        signal: {}, occurred_at: Time.current, received_at: Time.current)
      entry
      answer('pensionista', 'com')
      expect(cards).to be_empty
      expect(CraQualificationSession.sole.state).to eq('move')
    end
  end

  it 'moves a returning CTWA contact to qualification and captures QualifiedLead and MQL once' do
    entry
    allow(WhatsappTracking::DeliveryMode).to receive(:capture_inbox_ids).and_return([box.id])
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('WHATSAPP_TRACKING_CRA_DEDUP_SECRET').and_return('synthetic-dedup-secret')
    allow(WhatsappTracking::DeliveryMode).to receive(:production_inbox_ids).and_return([box.id])
    rule = instance_double(LeadAutomationRule, active?: true, pipeline_id: pipeline.id, pipeline_stage_id: initial.id)
    allow(LeadAutomations::CraAcquisition).to receive(:rule_for).with(box).and_return(rule)
    acquisition = LeadAcquisitionScopeEvent.create!(scope_key: 'client:cra', contact_id: contact.id, source: 'none', source_key: 'synthetic-acquisition', signal: {},
                                                     occurred_at: Time.current, received_at: Time.current)
    item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: initial, primary_contact: contact, conversation: conversation,
                                 custom_fields: { 'cra_projection' => { 'scope_event_id' => acquisition.id } })
    destination = WhatsappTrackingDestination.create!(inbox: box, name: 'Synthetic CTWA',
                                                       dataset_id: WhatsappTracking::CraConversion::MESSAGING_DATASET,
                                                       credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
    WhatsappTrackingRule.create!(inbox: box, name: 'QualifiedLead', draft: {
      'trigger' => 'stage_entered', 'event_name' => 'QualifiedLead', 'frequency' => 'contact',
      'mode' => 'production', 'destination_id' => destination.id, 'filters' => { 'stage_id' => target.id, 'origin' => 'ctwa' }
    }).publish!
    site_destination = WhatsappTrackingDestination.create!(inbox: box, name: 'Synthetic Website',
                                                            dataset_id: WhatsappTracking::CraConversion::WEBSITE_DATASET,
                                                            credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
    WhatsappTrackingRule.create!(inbox: box, name: 'MQL', draft: {
      'trigger' => 'stage_entered', 'event_name' => 'MQL', 'frequency' => 'contact',
      'mode' => 'production', 'destination_id' => site_destination.id, 'filters' => { 'stage_id' => target.id, 'origin' => 'website' }
    }).publish!
    sweep
    choose(CraQualificationSession.sole, 'militar', format: :list)
    sweep
    choose(CraQualificationSession.sole, 'reforma', format: :native)
    sweep
    expect(CraQualificationSession.sole).to have_attributes(step: 'reform_diagnosis', state: 'waiting', qualified: false)
    choose(CraQualificationSession.sole, 'com', format: :native)
    3.times { sweep }
    expect(item.reload.pipeline_stage_id).to eq(target.id)
    deliveries = WhatsappTrackingDelivery.all.group_by { |row| row.event.fetch('event_name') }
    expect(deliveries.keys).to contain_exactly('QualifiedLead', 'MQL')
    mql = deliveries.fetch('MQL').sole
    expect(mql.dataset_id).to eq(site_destination.dataset_id)
    expect(mql.event).to include('action_source' => 'system_generated')
    delivery = deliveries.fetch('QualifiedLead').sole
    expect(delivery).to have_attributes(mode: 'production', dataset_id: destination.dataset_id)
    expect(delivery.event).to include('event_name' => 'QualifiedLead')
    expect(delivery.event.dig('user_data', 'ctwa_clid')).to eq('synthetic_click')
    expect(provider).to have_received(:send_cra_qualification).with(anything, 'closing', anything).once
    expect(CraQualificationSession.sole.state).to eq('done')
  end
end
