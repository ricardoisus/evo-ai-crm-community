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

  it 'marks an ad entry from the conversion context when the ad referral is missing' do
    [{ conversionSource: 'FB_Ads' }, { entryPointConversionSource: 'ctwa_ad' }].each do |context|
      expect(extract({ conversation: 'Synthetic' }, contextInfo: context)[:signal]).to include('tracking_ad_entry' => true)
    end
    [{}, { entryPointConversionSource: 'click_to_chat_link' }, { entryPointConversionSource: 'post_cta' }].each do |context|
      expect(extract({ conversation: 'Synthetic' }, contextInfo: context)[:signal]).not_to have_key('tracking_ad_entry')
    end
  end

  it 'records no click signals outside an ad referral' do
    result = referral({ sourceType: 'post', mediaType: 1 }, conversionDelaySeconds: 5)

    expect(result[:signal]).not_to have_key('click')
  end

  # Same acceptance rules as the legacy normalizer (normalize.mjs), which these cards come from.
  describe 'ad fields' do
    def ad_signal(ad) = extract({ conversation: 'Synthetic' }, contextInfo: { externalAdReply: ad })[:signal]

    it 'reads the snake case keys of an ad referral' do
      signal = ad_signal(source_type: 'ad', source_id: '123', source_url: 'https://fb.me/abc')

      expect(signal).to include('source_id' => '123', 'source_url' => 'https://fb.me/abc', 'tracking_ad_referral' => true)
    end

    it 'keeps only a numeric ad ID' do
      expect(ad_signal(sourceType: 'ad', sourceId: 'abc')).not_to include('source_id', 'tracking_ad_referral')
    end

    it 'stores the ad link without query, fragment or default port' do
      {
        'https://fb.me/abc?utm=1#x' => 'https://fb.me/abc',
        'https://WWW.Instagram.com:443/p/xyz/?igsh=1' => 'https://www.instagram.com/p/xyz/',
        'https://facebook.com' => 'https://facebook.com/',
        'https://fb.me/anúncio novo' => 'https://fb.me/an%C3%BAncio%20novo'
      }.each { |input, stored| expect(ad_signal(sourceUrl: input)['source_url']).to eq(stored) }
    end

    it 'drops ad links outside the Meta hosts, without HTTPS or with credentials' do
      ['https://example.com/a', 'https://evilfb.me/a', 'https://fb.me.evil.test/a', 'http://fb.me/a',
       'https://user:secret@fb.me/a', 'not a url', '', 7].each do |input|
        expect(ad_signal(sourceUrl: input)).not_to have_key('source_url')
      end
    end

    it 'limits the title by characters, not bytes' do
      title = 'ç' * 255

      expect(ad_signal(title: title)['headline']).to eq(title)
      expect(ad_signal(headline: title)['headline']).to eq(title)
      expect(ad_signal(title: "#{title}ç")).not_to have_key('headline')
      expect(ad_signal(title: '   ')).not_to have_key('headline')
      # The legacy system counted UTF-16 units, so an emoji counts twice.
      expect(ad_signal(title: '😀' * 128)).not_to have_key('headline')
    end
  end
end
