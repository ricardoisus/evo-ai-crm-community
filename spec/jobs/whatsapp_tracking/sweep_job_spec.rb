# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WhatsappTracking::SweepJob do
  include ActiveJob::TestHelper

  let(:inbox) { Inbox.create!(name: 'Sweep', channel: Channel::WebWidget.create!(website_url: 'https://sweep.example.com')) }
  let(:visitor) { CraTrackingSiteVisitor.create!(visitor_key: 'b' * 64, expires_at: 1.day.from_now) }

  before do
    ActiveJob::Base.queue_adapter = :test
    # Retention must not depend on capture or delivery being switched on.
    stub_const('ENV', ENV.to_h.merge('WHATSAPP_TRACKING_OBSERVE_INBOX_IDS' => '', 'WHATSAPP_TRACKING_DELIVERY_ENABLED' => 'false'))
  end

  def delivery(status, occurred_at: 8.days.ago, index: 0, **extra)
    WhatsappTrackingDelivery.enqueue!(
      inbox_id: inbox.id, dataset_id: '123', credential_ref: 'WHATSAPP_TRACKING_META_TEST_TOKEN', event_name: 'Lead',
      event_id: index.to_s.rjust(64, '0'), occurred_at: occurred_at,
      attribution: { action_source: 'chat', ads_consent: true, phone: '+5511999999999' }, **extra
    ).tap { |row| row.update!(status: status) }
  end

  it 'expires held conversions after seven days and strips personal data from every finished one' do
    statuses = %w[pending retryable configuration_error exhausted uncertain expired sending]
    rows = statuses.each_with_index.map { |status, index| delivery(status, index: index) }
    rows.last.update!(claimed_at: Time.current)
    recent = delivery('configuration_error', occurred_at: 1.day.ago, index: 99)

    described_class.perform_now

    expect(rows.map { |row| row.reload.status }).to eq(%w[expired expired expired expired uncertain expired sending])
    expect(rows[0..-2].select { |row| row.event.key?('user_data') }).to be_empty
    expect(recent.reload).to have_attributes(status: 'configuration_error')
    expect(recent.event).to have_key('user_data')
  end

  it 'forgets expired website visitors without leaving a delivery that skips the consent check' do
    held = delivery('pending', occurred_at: 1.day.ago, consent_visitor_id: visitor.id)
    visitor.events.create!(event_id: SecureRandom.uuid, kind: 'page_view', fingerprint: 'c' * 64, occurred_at: Time.current)
    visitor.update!(expires_at: 1.second.ago)
    kept = CraTrackingSiteVisitor.create!(visitor_key: 'd' * 64, expires_at: 1.day.from_now)

    described_class.perform_now

    expect(CraTrackingSiteVisitor.ids).to eq([kept.id])
    expect(CraTrackingSiteEvent.count).to eq(0)
    expect(held.reload).to have_attributes(status: 'cancelled', consent_visitor_id: nil)
    expect(held.event).not_to have_key('user_data')
  end

  it 'purges old website events and intake receipts on the legacy retention windows' do
    old = visitor.events.create!(event_id: SecureRandom.uuid, kind: 'page_view', fingerprint: 'c' * 64,
                                 occurred_at: 181.days.ago, created_at: 181.days.ago)
    new_event = visitor.events.create!(event_id: SecureRandom.uuid, kind: 'page_view', fingerprint: 'c' * 64,
                                       occurred_at: Time.current)
    CraTrackingIntakeReceipt.create!(event_id: SecureRandom.uuid, fingerprint: 'e' * 64, created_at: 721.days.ago)
    receipt = CraTrackingIntakeReceipt.create!(event_id: SecureRandom.uuid, fingerprint: 'f' * 64, created_at: 700.days.ago)

    described_class.perform_now

    expect(CraTrackingSiteEvent.where(id: [old.id, new_event.id]).ids).to eq([new_event.id])
    expect(CraTrackingIntakeReceipt.ids).to eq([receipt.id])
  end

  it 'keeps dispatching when retention fails' do
    allow(WhatsappTrackingDelivery).to receive(:purge_expired!).and_raise(ActiveRecord::StatementInvalid, 'synthetic')
    stub_const('ENV', ENV.to_h.merge('WHATSAPP_TRACKING_DELIVERY_ENABLED' => 'true', 'WHATSAPP_TRACKING_DELIVERY_INBOX_IDS' => inbox.id))
    row = delivery('pending', occurred_at: 1.hour.ago, mode: 'test')

    described_class.perform_now

    expect(enqueued_jobs.map { |job| [job['job_class'], job['arguments']] }).to include(['WhatsappTracking::DeliverJob', [row.id]])
  end

  it 'does not let acquisitions that cannot be projected block the ones behind them' do
    stub_const('ENV', ENV.to_h.merge('WHATSAPP_TRACKING_DELIVERY_ENABLED' => 'true',
                                     'WHATSAPP_TRACKING_DELIVERY_INBOX_IDS' => inbox.id,
                                     'WHATSAPP_TRACKING_CRA_PRODUCTION_OWNER_INBOX_ID' => inbox.id))
    stub_const("#{described_class}::PROJECTION_BATCH", 1)
    ad = CraTrackingAd.create!(ad_id: '456', status: 'resolved', resolved_at: Time.current, next_attempt_at: Time.current)
    matches = Array.new(2) do |index|
      event = LeadAcquisitionScopeEvent.create!(scope_key: 'client:cra', contact_id: SecureRandom.uuid, source: 'ctwa',
                                                source_key: "blocked-#{index}", signal: { 'inbox_id' => inbox.id },
                                                occurred_at: Time.current, received_at: Time.current)
      CraTrackingAdMatch.create!(ad: ad, scope_event: event, created_at: (2 - index).hours.ago, updated_at: (2 - index).hours.ago)
    end
    clear_enqueued_jobs

    attempted = Array.new(2) do
      perform_enqueued_jobs(only: WhatsappTracking::ProjectAdJob) { described_class.perform_now }
      matches.map { |match| match.reload.updated_at > 1.minute.ago }
    end

    expect(attempted).to eq([[true, false], [true, true]])
  end
end
