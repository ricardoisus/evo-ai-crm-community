# frozen_string_literal: true

require 'rails_helper'

# From the webhook of the attached inbox to what the card shows, without any
# enrichment coming from outside the CRM.
RSpec.describe 'CRA native card enrichment', type: :request do
  include ActiveJob::TestHelper

  let(:user) { User.create!(name: 'Synthetic', email: "cra-native-#{SecureRandom.hex(5)}@example.com") }
  let(:pipeline) { Pipeline.create!(name: 'CRA synthetic', created_by: user) }
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001', provider_config: {
                                instance_name: 'CRA synthetic', attached_instance_id: LeadAutomations::CraAcquisition::INSTANCE_ID,
                                existing_instance_attached: true, attachment_state: 'active', attachment_started_at: 1,
                                attachment_token: 'synthetic-attach-token'
                              })
  end
  let(:inbox) { Inbox.create!(name: 'CRA synthetic', channel: channel, enable_auto_assignment: false) }
  let(:visitor_id) { 'a1' * 24 }
  let(:marker) { "﻿#{visitor_id.bytes.map { |byte| byte.to_s(2).rjust(8, '0').tr('01', "‌​") }.join}﻿" }
  let(:resolution) do
    { 'ad_id' => '123', 'ad_name' => 'Synthetic ad', 'adset_id' => '456', 'adset_name' => 'Synthetic set',
      'campaign_id' => '789', 'campaign_name' => 'Synthetic campaign' }
  end
  let(:signals) do
    { 'cra_device_os' => 'ios', 'cra_click_app' => 'instagram', 'cra_click_delay_seconds' => '12', 'cra_media_type' => 'image' }
  end

  before do
    ActiveJob::Base.queue_adapter = :test
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow(ActionCableListener.instance).to receive(:message_created)
    stub_const('ENV', ENV.to_h.merge('CRA_ACQUISITION_ENABLED' => 'true',
                                     'WHATSAPP_TRACKING_CRA_DEDUP_SECRET' => 'synthetic-dedup-secret',
                                     'WHATSAPP_TRACKING_OBSERVE_INBOX_IDS' => inbox.id))
    LeadAutomationRule.create!(name: 'CRA', active: true, acquisition_scope_key: 'client:cra', pipeline_id: pipeline.id,
                               pipeline_stage_id: (pipeline.pipeline_stages.first || pipeline.pipeline_stages.create!(name: 'New', position: 1)).id,
                               owner_id: user.id, conditions: {
                                 version: 1, operator: 'any',
                                 ctwa: { enabled: true, inbox_id: inbox.id, instance_name: 'CRA synthetic' },
                                 domain: { enabled: true, host: LeadAutomations::CraAcquisition::HOST }
                               })
  end

  it 'puts the click signals on the new card before the ad is resolved' do
    receive_click

    expect(card).to include(signals)
    expect(card['cra_resolution_status']).to eq('pending')
  end

  it 'keeps the click signals when the ad resolution is projected' do
    receive_click

    resolve_and_project

    expect(LeadAcquisitionEnrichment.sole.status).to eq('applied')
    expect(card).to include(signals.merge('cra_campaign_name' => 'Synthetic campaign', 'cra_ad_name' => 'Synthetic ad'))
  end

  it 'shows a renamed ad on the card after the renewal' do
    receive_click
    resolve_and_project
    ad = CraTrackingAd.sole
    ad.update!(next_attempt_at: Time.current)
    ad.finish!(ad.claim, status: 'resolved', resolution: resolution.merge('ad_name' => 'Renamed ad'))

    CraTrackingAdMatch.sole.project!
    perform_enqueued_jobs(only: LeadAutomations::ReconcileEnrichmentJob)

    expect(LeadAcquisitionEnrichment.order(:revision).pluck(:revision, :status)).to eq([[1, 'applied'], [2, 'applied']])
    expect(card).to include('cra_ad_name' => 'Renamed ad', 'cra_device_os' => 'ios')
  end

  describe 'a click that also carries the website journey marker' do
    it 'shows the UTMs of the website journey, without page or browser identifiers' do
      site_visit

      receive_click(text: "Synthetic#{marker}")

      expect(card).to include('utm_source' => 'synthetic-source', 'utm_campaign' => 'synthetic-campaign',
                              'cra_utm_campaign' => 'synthetic-campaign', 'cra_utm_posicionamento' => 'feed')
      expect(card['cra_first_touch']).to eq('utm_source' => 'synthetic-first')
      expect(card).not_to have_key('cra_page_url')
      expect(card.to_json).not_to include('synthetic-fbclid', visitor_id)
    end

    it 'adds them with the ad resolution when the journey arrives after the card' do
      receive_click(text: "Synthetic#{marker}")
      expect(card['utm_source']).to eq('MetaAds')
      site_visit

      resolve_and_project

      expect(card).to include('utm_source' => 'synthetic-source', 'utm_campaign' => 'synthetic-campaign',
                              'cra_campaign_name' => 'Synthetic campaign')
    end

    it 'shows none of them without advertising consent' do
      site_visit(ads: false)

      receive_click(text: "Synthetic#{marker}")
      resolve_and_project

      expect(card).to include('utm_source' => 'MetaAds', 'utm_campaign' => '789')
      expect(card).not_to have_key('cra_utm_campaign')
    end
  end

  def card
    pipeline.pipeline_items.sole.reload.custom_fields
  end

  def receive_click(text: 'Synthetic')
    data = { key: { id: 'synthetic-click', fromMe: false, remoteJid: '15550000002@s.whatsapp.net' }, pushName: 'Contato sintético',
             message: { conversation: text }, messageTimestamp: Time.current.to_f, source: 'ios',
             contextInfo: { conversionDelaySeconds: 12,
                            externalAdReply: { ctwaClid: 'synthetic_click', sourceId: '123', sourceType: 'ad', sourceApp: 'instagram', mediaType: 1 } } }
    perform_enqueued_jobs(only: [Webhooks::EvolutionAttachedJob, LeadAutomations::ProcessScopedEventJob]) do
      post '/webhooks/evolution_attached', params: { instance: 'CRA synthetic', event: 'messages.upsert', data: data }, as: :json,
                                           headers: { 'X-Evo-Attach-Token' => 'synthetic-attach-token' }
    end
    expect(response).to have_http_status(:ok)
  end

  def resolve_and_project
    ad = CraTrackingAd.sole
    ad.finish!(ad.claim, status: 'resolved', resolution: resolution)
    CraTrackingAdMatch.sole.project!
    perform_enqueued_jobs(only: LeadAutomations::ReconcileEnrichmentJob)
  end

  def site_visit(ads: true)
    WhatsappTracking::CraSiteIntake.new(secret: 'synthetic-dedup-secret').call(
      { 'kind' => 'site_batch', 'visitor_id' => visitor_id,
        'consent' => { 'at' => (Time.current.to_f * 1000).to_i, 'ads' => ads, 'version' => 'synthetic' },
        'first_touch' => { 'utm_source' => 'synthetic-first', 'page_url' => 'https://carolineribeiroadvogados.com/' },
        'last_touch' => { 'utm_source' => 'synthetic-source', 'utm_campaign' => 'synthetic-campaign', 'utm_posicionamento' => 'feed',
                          'page_url' => 'https://carolineribeiroadvogados.com/', 'fbclid' => 'synthetic-fbclid' },
        'events' => [{ 'event_id' => SecureRandom.uuid, 'type' => 'page_view', 'path' => '/', 'occurred_at' => 1.second.ago.iso8601 }] },
      rule: nil
    )
  end
end
