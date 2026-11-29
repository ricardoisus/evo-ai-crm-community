# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WhatsappTrackingDelivery do
  include ActiveSupport::Testing::TimeHelpers

  let(:inbox) { Inbox.create!(name: 'Tracking test inbox', channel: Channel::WebWidget.create!(website_url: 'https://test.example.com')) }
  let(:attributes) do
    {
      inbox_id: inbox.id, dataset_id: '123', credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN',
      event_name: 'Lead', event_id: 'a' * 64, occurred_at: Time.current,
      attribution: { action_source: 'chat', ads_consent: true, phone: '+5511999999999', text: 'private case details' }
    }
  end

  it 'deduplicates by inbox, event and destination and stores only the built Meta payload' do
    first = described_class.enqueue!(**attributes)
    expect(described_class.enqueue!(**attributes).id).to eq(first.id)
    expect(described_class.enqueue!(**attributes.merge(dataset_id: '456')).id).not_to eq(first.id)
    expect(described_class.enqueue!(**attributes.merge(mode: 'test')).id).not_to eq(first.id)
    expect(first.reload.event.to_json).not_to include('private case details', '5511999999999')
  end

  it 'claims each attempt once and retains only numeric receipt identifiers' do
    delivery = described_class.enqueue!(**attributes)
    duplicate_worker = described_class.find(delivery.id)
    expect(delivery.claim).to eq(1)
    expect(duplicate_worker.claim).to be_nil

    delivery.finish!(1, status: :retryable, http_status: 429, error_code: 4, raw: 'do not retain')
    expect(delivery.receipts.sole).to have_attributes(status: 'retryable', http_status: 429, error_code: 4)
    expect(delivery.claim).to be_nil

    travel 3.minutes do
      expect(duplicate_worker.claim).to eq(2)
      delivery.finish!(1, status: :accepted)
      expect(delivery.reload.status).to eq('sending')
      duplicate_worker.finish!(2, status: :accepted, http_status: 200)
    end
    expect(delivery.reload.status).to eq('accepted')
    expect(delivery.claim).to be_nil
  end

  it 'expires an event at seven days and leaves its identity claimed for deduplication' do
    delivery = described_class.enqueue!(**attributes.merge(occurred_at: 7.days.ago))
    expect(delivery.claim).to be_nil
    expect(delivery.reload.status).to eq('expired')
    expect(delivery.event).not_to have_key('user_data')
    expect(described_class.enqueue!(**attributes).id).to eq(delivery.id)
  end

  it 'removes personal data from every delivery of a revoked visitor and cancels what could still be sent' do
    visitor = CraTrackingSiteVisitor.create!(visitor_key: 'b' * 64, expires_at: 1.day.from_now)
    statuses = %w[pending retryable configuration_error exhausted sending uncertain expired rejected]
    rows = statuses.each_with_index.map do |status, index|
      row = described_class.enqueue!(**attributes.merge(event_id: index.to_s.rjust(64, '0'), consent_visitor_id: visitor.id))
      row.update!(status: status)
      row
    end

    described_class.cancel_visitor!(visitor.id)

    expect(rows.map { |row| row.reload.status }).to eq(%w[cancelled cancelled cancelled cancelled sending uncertain expired rejected])
    expect(rows.flat_map { |row| row.event.keys } & %w[user_data event_source_url]).to be_empty
  end

  it 'leaves an abandoned claim uncertain and excludes it from retry' do
    delivery = described_class.enqueue!(**attributes)
    delivery.claim
    travel 11.minutes do
      delivery.expire_claim!
      expect(delivery.receipts.sole.status).to eq('uncertain')
      expect(delivery.claim).to be_nil
      expect(described_class.ready).not_to include(delivery)
    end
  end
end
