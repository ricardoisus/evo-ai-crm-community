# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LeadAutomations::CraSignalExtractor do
  let(:inbox) { instance_double(Inbox, id: 'inbox', channel: instance_double(Channel::Whatsapp, provider_config: { 'instance_name' => 'CRA' })) }
  let(:visitor_id) { 'a1' * 24 }
  let(:marker) { "﻿#{visitor_id.bytes.map { |byte| byte.to_s(2).rjust(8, '0').tr('01', "‌​") }.join}﻿" }

  def extract(message)
    described_class.call({ key: { id: 'synthetic', fromMe: false, remoteJid: '15550000002@s.whatsapp.net' },
                           messageTimestamp: Time.current.to_i, message: message }, inbox: inbox, params: { instance: 'CRA' })
  end

  %w[videoMessage documentMessage].each do |type|
    it "reads the website journey marker from a #{type} caption" do
      expect(extract({ type => { caption: "Synthetic#{marker}" } })[:signal]['visitor_id']).to eq(visitor_id)
    end
  end
end
