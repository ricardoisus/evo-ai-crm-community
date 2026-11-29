# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CraTrackingAd do
  let(:ad) { described_class.create!(ad_id: '456', next_attempt_at: Time.current) }

  it 'keeps retrying a refused lookup and gives up after about a week' do
    ad.update!(attempt_count: 100)
    ad.finish!(ad.claim, status: 'forbidden')
    expect(ad.reload.status).to eq('forbidden')

    ad.update!(attempt_count: 169, next_attempt_at: Time.current)
    ad.finish!(ad.claim, status: 'not_found')

    expect(ad.reload.status).to eq('abandoned')
    expect(described_class.due).to be_empty
  end

  it 'looks an abandoned ad up again when a new referral names it' do
    ad.update!(status: 'abandoned', attempt_count: 170, next_attempt_at: 1.day.ago)

    described_class.referenced!('456')

    expect(ad.reload).to have_attributes(status: 'pending', attempt_count: 0)
    expect(described_class.due).to include(ad)
  end
end
