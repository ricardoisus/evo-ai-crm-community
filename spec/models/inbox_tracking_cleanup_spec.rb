# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Inbox, 'native tracking records' do
  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:disconnect_channel_provider)
  end

  it 'can be deleted together with its tracking destinations, rules, deliveries and receipts' do
    channel = Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001', provider_config: { instance_name: 'Gone' })
    inbox = described_class.create!(name: 'Gone', channel: channel)
    destination = WhatsappTrackingDestination.create!(inbox: inbox, name: 'Web', dataset_id: '123',
                                                      credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN')
    WhatsappTrackingRule.create!(inbox: inbox, name: 'Rule', draft: { destination_id: destination.id })
    delivery = WhatsappTrackingDelivery.enqueue!(inbox_id: inbox.id, dataset_id: '123', credential_ref: destination.credential_ref,
                                                 event_name: 'Lead', event_id: 'd' * 64, occurred_at: Time.current,
                                                 attribution: { action_source: 'chat', ads_consent: true, phone: '+5511999999999' })
    delivery.claim
    delivery.finish!(1, status: :accepted)

    inbox.destroy!

    expect([WhatsappTrackingDestination, WhatsappTrackingRule, WhatsappTrackingDelivery, WhatsappTrackingReceipt].map(&:count))
      .to eq([0, 0, 0, 0])
  end
end
