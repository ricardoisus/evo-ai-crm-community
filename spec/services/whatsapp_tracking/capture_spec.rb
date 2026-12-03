# frozen_string_literal: true

require 'rails_helper'
require 'geocoder/results/geoip2'

RSpec.describe WhatsappTracking::Capture do
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001',
                              provider_config: { instance_name: 'CRA', attached_instance_id: LeadAutomations::CraAcquisition::INSTANCE_ID })
  end
  let(:inbox) { Inbox.create!(name: 'CRA tracking observation', channel: channel) }
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+15550000002') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '15550000002') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:destination) do
    WhatsappTrackingDestination.create!(inbox: inbox, name: 'CTWA', dataset_id: WhatsappTracking::CraConversion::MESSAGING_DATASET,
                                        credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
  end
  let(:signal) do
    { 'inbox_id' => inbox.id, 'instance_id' => LeadAutomations::CraAcquisition::INSTANCE_ID,
      'ctwa_clid' => 'synthetic_click', 'tracking_click_verified' => true }
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow(WhatsappTracking::DeliveryMode).to receive(:capture_inbox_ids).and_return([inbox.id])
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('WHATSAPP_TRACKING_CRA_DEDUP_SECRET').and_return('synthetic-dedup-secret')
  end

  it 'captures real inbox message creation only for eligible input and omits private message data' do
    publish('message_received', 'LeadSubmitted')
    message = { inbox: inbox, conversation: conversation, content: 'synthetic private case', message_type: 'incoming',
                content_attributes: { lead_acquisition: signal } }
    Message.create!(**message, source_id: 'private', private: true)
    Message.create!(**message, source_id: 'imported', source: 'imported')
    Message.create!(**message, source_id: 'failed', status: 'failed')
    Message.create!(**message, source_id: 'fallback', content_attributes: { lead_acquisition: signal.except('tracking_click_verified') })
    expect(WhatsappTrackingDelivery.count).to eq(0)

    Message.create!(**message, source_id: 'first')
    Message.create!(**message, source_id: 'second')
    row = WhatsappTrackingDelivery.sole
    expect(row).to have_attributes(mode: 'observation', status: 'observed')
    expect(row.event).to include('event_name' => 'LeadSubmitted')
    expect(row.event.to_json).not_to include('synthetic private case', 'synthetic_click', '15550000002')
    expect(row.claim).to be_nil
  end

  it 'ignores a WhatsApp inbox attached to another instance even when allowlisted' do
    channel.update!(provider_config: { instance_name: 'Other', attached_instance_id: SecureRandom.uuid })
    publish('message_received', 'LeadSubmitted')

    Message.create!(inbox: inbox, conversation: conversation, source_id: 'other-instance', message_type: 'incoming',
                    content_attributes: { lead_acquisition: signal })

    expect(WhatsappTrackingDelivery.count).to eq(0)
  end

  it 'does not reserve a contact conversion for an out-of-window provider event' do
    publish('message_received', 'LeadSubmitted')
    message = { inbox: inbox, conversation: conversation, message_type: 'incoming', content: 'Synthetic acquisition' }
    Message.create!(**message, source_id: 'expired', content_attributes: { lead_acquisition: signal.merge('occurred_at' => 8.days.ago.iso8601) })
    expect(WhatsappTrackingDelivery.count).to eq(0)

    Message.create!(**message, source_id: 'current', content_attributes: { lead_acquisition: signal })
    expect(WhatsappTrackingDelivery.sole.status).to eq('observed')
  end

  it 'evaluates sent messages only when a provider ID is attached' do
    publish('message_sent', 'LeadSubmitted')
    LeadAcquisitionScopeEvent.create!(scope_key: 'client:cra', contact_id: contact.id, source: 'ctwa',
                                      source_key: 'synthetic-acquisition', signal: signal, occurred_at: Time.current,
                                      received_at: Time.current)
    message = Message.create!(inbox: inbox, conversation: conversation, message_type: 'outgoing', content: 'Synthetic outgoing')
    expect(WhatsappTrackingDelivery.count).to eq(0)
    message.update!(source_id: 'provider-confirmed')
    expect(WhatsappTrackingDelivery.sole.status).to eq('observed')
  end

  it 'captures a qualified stage transition once per contact and evaluates the previous stage' do
    user = User.create!(email: 'tracking-stage@example.com', name: 'Stage tester')
    pipeline = Pipeline.create!(name: 'Tracking pipeline', created_by: user)
    initial = pipeline.pipeline_stages.create!(name: 'Entrada', position: 1)
    qualified = pipeline.pipeline_stages.create!(name: 'Pré-Qualificado', position: 2)
    inbound = Message.create!(inbox: inbox, conversation: conversation, message_type: 'incoming', source_id: 'stage-acquisition',
                              content: 'Synthetic acquisition', content_attributes: { lead_acquisition: signal })
    LeadAcquisitionScopeEvent.create!(scope_key: 'client:cra', contact_id: contact.id, source: 'ctwa',
                                      source_key: 'synthetic-stage-acquisition', message_id: inbound.id, signal: signal,
                                      occurred_at: Time.current, received_at: Time.current)
    publish('stage_entered', 'QualifiedLead', filters: { stage_id: qualified.id, from_stage_id: initial.id })
    item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: initial, conversation: conversation)
    expect(WhatsappTrackingDelivery.count).to eq(0)

    item.update!(pipeline_stage: qualified)
    item.update!(pipeline_stage: initial)
    item.update!(pipeline_stage: qualified)
    expect(WhatsappTrackingDelivery.sole.event).to include('event_name' => 'QualifiedLead')
  end

  it 'adds one website MQL to a WhatsApp qualification only with a verified browser journey' do
    visitor_id = 'a' * 48
    site_target = WhatsappTrackingDestination.create!(inbox: inbox, name: 'Website', dataset_id: WhatsappTracking::CraConversion::WEBSITE_DATASET,
                                                      credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
    user = User.create!(email: 'mql-stage@example.com', name: 'Stage tester')
    pipeline = Pipeline.create!(name: 'Tracking pipeline', created_by: user)
    initial = pipeline.pipeline_stages.create!(name: 'Entrada', position: 1)
    qualified = pipeline.pipeline_stages.create!(name: 'Pré-Qualificado', position: 2)
    allow(WhatsappTracking::DeliveryMode).to receive(:production_inbox_ids).and_return([inbox.id])
    contact.update!(name: 'Márcia de Souza', email: 'marcia@example.com')
    allow(File).to receive(:file?).and_call_original
    allow(File).to receive(:file?).with(GeocoderConfiguration::LOOK_UP_DB).and_return(true)
    geo = instance_double(Geocoder::Result::Geoip2, city: 'São Paulo', state_code: 'SP', country_code: 'BR', postal_code: '01234-567')
    expect(Geocoder).to receive(:search).with('8.8.8.8', ip_lookup: :geoip2).at_least(:once).and_return([geo])
    publish('stage_entered', 'QualifiedLead', filters: { stage_id: qualified.id }, mode: 'production')
    publish('stage_entered', 'MQL', filters: { stage_id: qualified.id, origin: 'website' }, target: site_target, mode: 'production')
    publish('message_received', 'Lead', filters: { origin: 'website' }, target: site_target, mode: 'production')
    Message.create!(inbox: inbox, conversation: conversation, message_type: 'incoming', source_id: 'mql-ad',
                    content: 'Synthetic acquisition', content_attributes: { lead_acquisition: signal })
    item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: initial, conversation: conversation)
    item.update!(pipeline_stage: qualified)
    ctwa = WhatsappTrackingDelivery.sole.event
    expect(ctwa).to include('event_name' => 'QualifiedLead', 'action_source' => 'business_messaging')
    expect(ctwa['user_data']).to include('ctwa_clid' => 'synthetic_click', 'em' => [Digest::SHA256.hexdigest('marcia@example.com')])
    expect(ctwa['user_data'].keys).not_to include('ct', 'st', 'country', 'client_ip_address')

    WhatsappTracking::CraSiteIntake.new(secret: 'synthetic-dedup-secret').call({
      'kind' => 'site_batch', 'visitor_id' => visitor_id,
      'consent' => { 'at' => (Time.current.to_f * 1000).to_i, 'ads' => true, 'version' => 'synthetic' },
      'first_touch' => {}, 'last_touch' => {}, 'browser' => { 'client_user_agent' => 'Synthetic browser', 'client_ip_address' => '8.8.8.8' },
      'events' => [{ 'event_id' => SecureRandom.uuid, 'type' => 'whatsapp_click', 'path' => '/',
                     'occurred_at' => Time.current.iso8601 }]
    }, rule: nil)
    site_signal = signal.except('ctwa_clid', 'tracking_click_verified').merge('visitor_id' => visitor_id)
    Message.create!(inbox: inbox, conversation: conversation, message_type: 'incoming', source_id: 'mql-site',
                    content: 'Synthetic journey', content_attributes: { lead_acquisition: site_signal })
    CraTrackingCandidate.sole.reconcile!
    2.times do
      item.update!(pipeline_stage: initial)
      item.update!(pipeline_stage: qualified)
    end
    expect(WhatsappTrackingDelivery.count).to eq(3)
    site = WhatsappTrackingDelivery.where(dataset_id: site_target.dataset_id).map(&:event).index_by { |event| event['event_name'] }
    expect(site.keys).to contain_exactly('Lead', 'MQL')
    keys = { 'fn' => 'marcia', 'ln' => 'desouza', 'ct' => 'saopaulo', 'st' => 'sp', 'country' => 'br', 'zp' => '01234567' }
           .transform_values { |value| [Digest::SHA256.hexdigest(value)] }
    external_ids = [Digest::SHA256.hexdigest("cra:#{visitor_id}"), *ctwa['user_data']['external_id']]
    site.each_value do |event|
      expect(event['user_data']).to include(keys.merge('client_ip_address' => '8.8.8.8', 'external_id' => external_ids))
    end
  end

  it 'reconciles a provider message that arrives before the site click and stops processing revoked visitors' do
    visitor_id = 'a' * 48
    site_target = WhatsappTrackingDestination.create!(inbox: inbox, name: 'Website', dataset_id: WhatsappTracking::CraConversion::WEBSITE_DATASET,
                                                      credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
    publish('message_received', 'Lead', filters: { origin: 'website' }, target: site_target)
    attribution = signal.except('ctwa_clid', 'tracking_click_verified').merge('visitor_id' => visitor_id)
    message = { inbox: inbox, conversation: conversation, content: 'synthetic message', message_type: 'incoming',
                content_attributes: { lead_acquisition: attribution } }
    Message.create!(**message, source_id: 'before-site-click')
    candidate = CraTrackingCandidate.sole
    candidate.reconcile!
    expect(candidate.reload.status).to eq('pending')
    expect(WhatsappTrackingDelivery.count).to eq(0)

    intake = WhatsappTracking::CraSiteIntake.new(secret: 'synthetic-dedup-secret')
    intake.call({
                  'kind' => 'site_batch', 'visitor_id' => visitor_id,
                  'consent' => { 'at' => (Time.current.to_f * 1000).to_i, 'ads' => true, 'version' => 'synthetic' },
                  'first_touch' => {}, 'last_touch' => {},
                  'events' => [{ 'event_id' => SecureRandom.uuid, 'type' => 'whatsapp_click', 'path' => '/',
                                 'occurred_at' => Time.current.iso8601 }]
                }, rule: nil)
    candidate.reconcile!
    expect(candidate.reload.status).to eq('observed')
    expect(WhatsappTrackingDelivery.sole.event).to include('event_name' => 'Lead', 'action_source' => 'website')
    expect(WhatsappTrackingDelivery.sole.event).not_to have_key('user_data')

    intake.call({ 'kind' => 'revoke', 'visitor_id' => visitor_id, 'revoked_at' => Time.current.iso8601 }, rule: nil)
    Message.create!(**message, source_id: 'after-revocation')
    expect(CraTrackingCandidate.count).to eq(1)
  end

  it 'uses the legacy chat route for verified ad referrals after resolving the CRA ad account' do
    site_target = WhatsappTrackingDestination.create!(inbox: inbox, name: 'Chat dataset', dataset_id: WhatsappTracking::CraConversion::WEBSITE_DATASET,
                                                      credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
    publish('message_received', 'Lead', filters: { origin: 'chat' }, target: site_target)
    referral = signal.except('ctwa_clid', 'tracking_click_verified').merge('source_id' => '456', 'tracking_ad_referral' => true)
    Message.create!(inbox: inbox, conversation: conversation, message_type: 'incoming', source_id: 'ad-only',
                    content_attributes: { lead_acquisition: referral }, content: 'Synthetic ad referral')
    candidate = CraTrackingCandidate.sole
    expect(candidate).to have_attributes(visitor_key: nil, ad_id: '456')
    expect(WhatsappTrackingDelivery.count).to eq(0)
    CraTrackingAd.sole.update!(status: 'resolved')
    candidate.reconcile!

    expect(WhatsappTrackingDelivery.sole.event).to include('event_name' => 'Lead', 'action_source' => 'chat')
  end

  def publish(trigger, event_name, filters: {}, target: destination, mode: 'test')
    rule = WhatsappTrackingRule.create!(inbox: inbox, name: "#{trigger} #{event_name}", draft: {
      trigger: trigger, event_name: event_name, mode: mode, frequency: 'contact',
      destination_id: target.id, filters: { origin: 'ctwa' }.merge(filters)
    })
    rule.publish!
  end
end
