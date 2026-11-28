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
