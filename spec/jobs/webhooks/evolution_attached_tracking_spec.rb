# frozen_string_literal: true

require 'rails_helper'

# Goes through the real ingress of the attached WhatsApp inbox, which stores
# every live observation as `source: imported`.
RSpec.describe Webhooks::EvolutionAttachedJob, 'native tracking capture' do
  include ActiveJob::TestHelper

  let(:instance_name) { 'CRA synthetic' }
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001', provider_config: {
                                instance_name: instance_name, attached_instance_id: LeadAutomations::CraAcquisition::INSTANCE_ID,
                                existing_instance_attached: true, attachment_state: 'active', attachment_started_at: 100
                              })
  end
  let(:inbox) { Inbox.create!(name: 'CRA synthetic', channel: channel, enable_auto_assignment: false) }
  let(:user) { User.create!(name: 'Synthetic', email: "tracking-ingress-#{SecureRandom.hex(5)}@example.com") }
  let(:visitor_id) { 'a1' * 24 }
  let(:web_destination) { destination('Website', WhatsappTracking::CraConversion::WEBSITE_DATASET) }
  let(:ctwa_destination) { destination('CTWA', WhatsappTracking::CraConversion::MESSAGING_DATASET) }

  before do
    ActiveJob::Base.queue_adapter = :test
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    stub_const('ENV', ENV.to_h.merge('CRA_ACQUISITION_ENABLED' => 'true',
                                     'WHATSAPP_TRACKING_CRA_DEDUP_SECRET' => 'synthetic-dedup-secret',
                                     'WHATSAPP_TRACKING_OBSERVE_INBOX_IDS' => inbox.id))
    acquisition_rule
  end

  it 'observes LeadSubmitted for a received click-to-WhatsApp message' do
    publish('message_received', 'LeadSubmitted', 'ctwa', ctwa_destination)

    whatsapp_message(context: { externalAdReply: { ctwaClid: 'synthetic_click', sourceId: '123' } })

    expect(inbox.messages.sole).to be_imported
    expect(WhatsappTrackingDelivery.sole).to have_attributes(mode: 'observation', status: 'observed',
                                                             rule_name: 'message_received ctwa', rule_trigger: 'message_received')
    expect(WhatsappTrackingDelivery.sole.event).to include('event_name' => 'LeadSubmitted')
  end

  it 'observes Lead for a received message carrying the website journey marker' do
    publish('message_received', 'Lead', 'website', web_destination)

    whatsapp_message(text: "Synthetic#{marker(visitor_id)}")
    candidate = CraTrackingCandidate.sole
    site_click(visitor_id)
    candidate.reconcile!

    expect(candidate.reload.status).to eq('observed')
    expect(WhatsappTrackingDelivery.sole.event).to include('event_name' => 'Lead', 'action_source' => 'website')
  end

  it 'observes Lead for a received ad referral once the ad is resolved' do
    publish('message_received', 'Lead', 'chat', web_destination)

    whatsapp_message(context: { externalAdReply: { sourceId: '456', sourceType: 'ad' } })
    candidate = CraTrackingCandidate.sole
    CraTrackingAd.sole.update!(status: 'resolved')
    candidate.reconcile!

    expect(candidate.reload.status).to eq('observed')
    expect(WhatsappTrackingDelivery.sole.event).to include('event_name' => 'Lead', 'action_source' => 'chat')
  end

  it 'observes a message sent from the phone once, even when its status changes later' do
    publish('message_sent', 'LeadSubmitted', 'ctwa', ctwa_destination, frequency: 'occurrence')
    whatsapp_message(context: { externalAdReply: { ctwaClid: 'synthetic_click', sourceId: '123' } })
    expect(WhatsappTrackingDelivery.count).to eq(0)

    whatsapp_message(id: 'synthetic-reply', from_me: true)
    ingest(event: 'messages.update', data: { keyId: 'synthetic-reply', fromMe: true, status: 'READ' })

    expect(WhatsappTrackingDelivery.sole).to have_attributes(status: 'observed')
  end

  it 'reads the click when the provider splits the context between the envelope and the message' do
    publish('message_received', 'LeadSubmitted', 'ctwa', ctwa_destination)

    ingest(event: 'messages.upsert', data: {
             key: { id: 'split-context', fromMe: false, remoteJid: '15550000002@s.whatsapp.net' }, pushName: 'Contato sintético',
             contextInfo: { expiration: 0 }, messageTimestamp: Time.current.to_i,
             message: { extendedTextMessage: { text: 'Synthetic', contextInfo: { externalAdReply: { ctwaClid: 'synthetic_click' } } } }
           })

    expect(WhatsappTrackingDelivery.sole.event).to include('event_name' => 'LeadSubmitted')
  end

  it 'does not track a number configured as ignored, while keeping its messages' do
    stub_const('ENV', ENV.to_h.merge('WHATSAPP_TRACKING_CRA_IGNORED_PHONES' => '+1 555 000 0002, 5500000000000'))
    publish('message_received', 'LeadSubmitted', 'ctwa', ctwa_destination)

    whatsapp_message(context: { externalAdReply: { ctwaClid: 'synthetic_click' } })
    whatsapp_message(text: "Synthetic#{marker(visitor_id)}")

    expect(inbox.messages.count).to eq(2)
    expect(WhatsappTrackingDelivery.count).to eq(0)
    expect(CraTrackingCandidate.count).to eq(0)
  end

  it 'keeps history from before the attachment out of tracking' do
    publish('message_received', 'LeadSubmitted', 'ctwa', ctwa_destination)

    whatsapp_message(context: { externalAdReply: { ctwaClid: 'synthetic_click', sourceId: '123' } }, timestamp: 10)

    expect(inbox.messages.count).to eq(0)
    expect(WhatsappTrackingDelivery.count).to eq(0)
  end

  it 'keeps accepting messages when tracking fails unexpectedly' do
    publish('message_received', 'LeadSubmitted', 'ctwa', ctwa_destination)
    allow(WhatsappTracking::RuleMatcher).to receive(:new).and_raise(NoMethodError, 'synthetic defect')

    whatsapp_message(context: { externalAdReply: { ctwaClid: 'synthetic_click', sourceId: '123' } })

    expect(inbox.messages.count).to eq(1)
    expect(WhatsappTrackingDelivery.count).to eq(0)
  end

  it 'keeps accepting messages when queuing a site candidate fails unexpectedly' do
    allow(CraTrackingCandidate).to receive(:capture!).and_raise(NoMethodError, 'synthetic defect')

    whatsapp_message(text: "Synthetic#{marker(visitor_id)}")

    expect(inbox.messages.count).to eq(1)
  end

  describe 'QualifiedLead when the card enters the stage' do
    let(:rule) { LeadAutomationRule.find_by!(acquisition_scope_key: 'client:cra') }
    let(:pipeline) { Pipeline.find(rule.pipeline_id) }
    let(:qualified_stage) { pipeline.pipeline_stages.create!(name: 'Pré-Qualificado', position: 9) }
    let(:click) { { externalAdReply: { ctwaClid: 'synthetic_click', sourceId: '123', sourceType: 'ad' } } }
    let(:ad_only) { { externalAdReply: { sourceId: '456', sourceType: 'ad' } } }

    before do
      publish_qualified('ctwa', ctwa_destination)
      publish_qualified('chat', web_destination)
    end

    it 'qualifies a click captured since tracking was installed' do
      whatsapp_message(context: click)

      qualify

      expect(qualified_events).to eq(['business_messaging'])
    end

    it 'qualifies an acquisition older than tracking, proven by its applied enrichment' do
      before_tracking { whatsapp_message(id: 'synthetic-first', context: click) }
      enrich('ctwa', 'ctwa_clid' => 'synthetic_click', 'source_id' => '123')

      qualify

      expect(LeadAcquisitionEnrichment.sole.status).to eq('applied')
      expect(qualified_events).to eq(['business_messaging'])
    end

    it 'qualifies an ad referral without click older than tracking, proven by the legacy chat enrichment' do
      before_tracking { whatsapp_message(id: 'synthetic-first', context: ad_only) }
      enrich('chat', 'source_id' => '456')

      qualify

      expect(LeadAcquisitionEnrichment.sole.status).to eq('review')
      expect(qualified_events).to eq(['chat'])
    end

    it 'ignores a quarantined enrichment that does not match the message it names' do
      before_tracking { whatsapp_message(id: 'synthetic-first', context: ad_only) }
      enrich('chat', 'source_id' => '999')

      qualify

      expect(qualified_events).to be_empty
    end

    it 'qualifies a click that came after an organic first contact' do
      whatsapp_message(text: 'Synthetic organic')
      whatsapp_message(context: click)

      qualify

      expect(LeadAcquisitionScopeEvent.sole.source).to eq('none')
      expect(qualified_events).to eq(['business_messaging'])
    end

    it 'qualifies a resolved ad referral that came after an organic first contact' do
      whatsapp_message(text: 'Synthetic organic')
      whatsapp_message(context: ad_only)
      CraTrackingAd.sole.update!(status: 'resolved')

      qualify

      expect(qualified_events).to eq(['chat'])
    end

    it 'does not qualify a contact without any acquisition proof' do
      whatsapp_message(text: 'Synthetic organic')
      before_tracking { whatsapp_message(context: click) }

      qualify

      expect(qualified_events).to be_empty
    end

    it 'does not send again a QualifiedLead already delivered by the legacy sender' do
      stub_const('ENV', ENV.to_h.merge('WHATSAPP_TRACKING_DELIVERY_ENABLED' => 'true',
                                       'WHATSAPP_TRACKING_DELIVERY_INBOX_IDS' => inbox.id,
                                       'WHATSAPP_TRACKING_CRA_PRODUCTION_OWNER_INBOX_ID' => inbox.id))
      WhatsappTrackingRule.where(inbox: inbox).find_each do |record|
        record.update!(draft: record.draft.merge('mode' => 'production'))
        record.publish!
      end
      whatsapp_message(context: click)
      contact_key = OpenSSL::HMAC.hexdigest('SHA256', 'synthetic-dedup-secret', '15550000002')
      WhatsappTracking::CraMetaReceiptImport.new(inbox: inbox).call(
        [{ 'event_id' => Digest::SHA256.hexdigest("cra:v1:qualified:#{contact_key}"), 'event_name' => 'QualifiedLead',
           'action_source' => 'business_messaging', 'status' => 'sent', 'occurred_at' => 1.day.ago.iso8601(6),
           'receipt_at' => 1.day.ago.iso8601(6), 'attempts' => 1, 'http_status' => 200 }], commit: true
      )

      expect { qualify }.not_to change(WhatsappTrackingDelivery, :count)

      expect(WhatsappTrackingDelivery.sole).to have_attributes(mode: 'production', status: 'accepted')
      expect(enqueued_jobs.pluck(:job)).not_to include(WhatsappTracking::DeliverJob)
    end

    def qualified_events
      WhatsappTrackingDelivery.where("event ->> 'event_name' = 'QualifiedLead'").map { |row| row.event['action_source'] }
    end

    # Data written before the module was installed: no capture and none of the
    # flags the extractor only started to record with it.
    def before_tracking
      previous = ENV.to_h
      stub_const('ENV', previous.merge('WHATSAPP_TRACKING_OBSERVE_INBOX_IDS' => ''))
      yield
      stub_const('ENV', previous)
      flags = %w[tracking_click_verified tracking_ad_referral tracking_ad_entry]
      inbox.messages.reload.each do |message|
        stored = message.content_attributes['lead_acquisition']
        next unless stored

        message.update_columns(content_attributes: message.content_attributes.merge('lead_acquisition' => stored.except(*flags)))
      end
      LeadAcquisitionScopeEvent.find_each { |event| event.update_columns(signal: event.signal.except(*flags)) }
    end

    def enrich(source, attributes)
      event = LeadAcquisitionScopeEvent.sole
      payload = { 'version' => 1, 'revision' => 1, 'acquisition_id' => SecureRandom.uuid, 'source' => source,
                  'instance_id' => LeadAutomations::CraAcquisition::INSTANCE_ID, 'phone_number' => '+15550000002',
                  'provider_message_id' => 'synthetic-first', 'occurred_at' => event.occurred_at.iso8601(6) }.merge(attributes)
      LeadAutomations::ReceiveEnrichment.call(rule, payload)
      LeadAutomations::ReconcileEnrichment.call(LeadAcquisitionEnrichment.sole.id)
    end

    def qualify
      conversation = inbox.conversations.sole
      item = PipelineItem.find_by(pipeline_id: pipeline.id) ||
             PipelineItem.create!(pipeline: pipeline, pipeline_stage_id: rule.pipeline_stage_id, conversation: conversation)
      item.update!(pipeline_stage: qualified_stage)
    end

    def publish_qualified(origin, target)
      WhatsappTrackingRule.create!(inbox: inbox, name: "qualified #{origin}", draft: {
                                     trigger: 'stage_entered', event_name: 'QualifiedLead', mode: 'test', frequency: 'contact',
                                     destination_id: target.id, filters: { origin: origin, stage_id: qualified_stage.id }
                                   }).publish!
    end
  end

  def whatsapp_message(id: SecureRandom.hex(8), from_me: false, text: 'Synthetic', context: nil, timestamp: Time.current.to_i)
    data = { key: { id: id, fromMe: from_me, remoteJid: '15550000002@s.whatsapp.net' }, pushName: 'Contato sintético',
             message: { conversation: text }, messageTimestamp: timestamp }
    data[:contextInfo] = context if context
    ingest(event: 'messages.upsert', data: data)
  end

  def ingest(event:, data:)
    payload = { instance: instance_name, event: event, data: data, lead_automation_received_at: Time.current.iso8601(6) }
    described_class.new.perform(channel.id, payload.deep_stringify_keys)
  end

  def marker(id)
    "\uFEFF#{id.bytes.map { |byte| byte.to_s(2).rjust(8, '0').tr('01', "\u200C\u200B") }.join}\uFEFF"
  end

  def site_click(id)
    WhatsappTracking::CraSiteIntake.new(secret: 'synthetic-dedup-secret').call(
      { 'kind' => 'site_batch', 'visitor_id' => id,
        'consent' => { 'at' => (Time.current.to_f * 1000).to_i, 'ads' => true, 'version' => 'synthetic' },
        'first_touch' => {}, 'last_touch' => {},
        'events' => [{ 'event_id' => SecureRandom.uuid, 'type' => 'whatsapp_click', 'path' => '/',
                       'occurred_at' => 1.second.ago.iso8601 }] }, rule: nil
    )
  end

  def acquisition_rule
    pipeline = Pipeline.create!(name: 'CRA synthetic', created_by: user)
    stage = pipeline.pipeline_stages.first || pipeline.pipeline_stages.create!(name: 'Entrada', position: 1)
    LeadAutomationRule.create!(name: 'CRA', active: true, acquisition_scope_key: 'client:cra', pipeline_id: pipeline.id,
                               pipeline_stage_id: stage.id, owner_id: user.id, conditions: {
                                 version: 1, operator: 'any',
                                 ctwa: { enabled: true, inbox_id: inbox.id, instance_name: instance_name },
                                 domain: { enabled: true, host: LeadAutomations::CraAcquisition::HOST }
                               })
  end

  def destination(name, dataset_id)
    WhatsappTrackingDestination.create!(inbox: inbox, name: name, dataset_id: dataset_id,
                                        credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
  end

  def publish(trigger, event_name, origin, target, frequency: 'contact')
    WhatsappTrackingRule.create!(inbox: inbox, name: "#{trigger} #{origin}", draft: {
                                   trigger: trigger, event_name: event_name, mode: 'test', frequency: frequency,
                                   destination_id: target.id, filters: { origin: origin }
                                 }).publish!
  end
end
