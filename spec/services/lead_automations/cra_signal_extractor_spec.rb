# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LeadAutomations::CraSignalExtractor do
  let(:inbox) { instance_double(Inbox, id: 'inbox', channel: instance_double(Channel::Whatsapp, provider_config: { 'instance_name' => 'CRA' })) }
  let(:visitor_id) { 'a1' * 24 }
  let(:marker) { "﻿#{visitor_id.bytes.map { |byte| byte.to_s(2).rjust(8, '0').tr('01', "‌​") }.join}﻿" }

  def extract(message, **envelope)
    described_class.call({ key: { id: 'synthetic', fromMe: false, remoteJid: '15550000002@s.whatsapp.net' },
                           messageTimestamp: Time.current.to_i, message: message, **envelope }, inbox: inbox, params: { instance: 'CRA' })
  end

  def referral(ad = {}, **context)
    extract({ conversation: 'Synthetic' }, source: 'android',
                                           contextInfo: { externalAdReply: { sourceType: 'ad', sourceId: '123' }.merge(ad), **context })
  end

  %w[videoMessage documentMessage].each do |type|
    it "reads the website journey marker from a #{type} caption" do
      expect(extract({ type => { caption: "Synthetic#{marker}" } })[:signal]['visitor_id']).to eq(visitor_id)
    end
  end

  # The legacy system stopped on 17/11: what these fields decode to is not the click ID.
  it 'does not derive a click ID from ctwaPayload or conversionData' do
    encoded = Base64.urlsafe_encode64('Afsynthetic_payload_value', padding: false)

    results = [referral({ ctwaPayload: encoded }), referral(ctwaPayload: encoded), referral(conversionData: encoded)]

    expect(results.map { |result| result[:source] }).to all(eq('none'))
    expect(results.map { |result| result[:signal]['ctwa_clid'] }).to all(be_nil)
  end

  it 'records the device, app, delay and format of a click on an ad' do
    result = referral({ mediaType: 2, sourceApp: 'instagram' }, conversionDelaySeconds: 12, entryPointConversionApp: 'facebook')

    expect(result[:signal]['click']).to eq('device_os' => 'android', 'click_app' => 'instagram',
                                           'click_delay_seconds' => '12', 'media_type' => 'video')
  end

  it 'falls back to the entry point conversion fields' do
    result = referral({ mediaType: '1' }, entryPointConversionApp: 'facebook', entryPointConversionDelaySeconds: '0')

    expect(result[:signal]['click']).to include('click_app' => 'facebook', 'click_delay_seconds' => '0', 'media_type' => 'image')
  end

  it 'drops values outside what the legacy system accepted' do
    result = extract({ conversation: 'Synthetic' }, source: 'unknown', contextInfo: {
                       conversionDelaySeconds: 2_592_001,
                       externalAdReply: { sourceType: 'ad', mediaType: 3, sourceApp: 'Not An App' }
                     })

    expect(result[:signal]).not_to have_key('click')
    expect(referral(conversionDelaySeconds: 1.5)[:signal]['click']).to eq('device_os' => 'android')
    expect(referral(conversionDelaySeconds: { low: 1 })[:signal]['click']).to eq('device_os' => 'android')
  end

  it 'records no click signals outside an ad referral' do
    result = referral({ sourceType: 'post', mediaType: 1 }, conversionDelaySeconds: 5)

    expect(result[:signal]).not_to have_key('click')
  end
end
