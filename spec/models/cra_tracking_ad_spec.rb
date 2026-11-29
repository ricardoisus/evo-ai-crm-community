# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CraTrackingAd do
  include ActiveSupport::Testing::TimeHelpers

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

  describe 'renewal of a resolved ad' do
    let(:names) { { 'ad_id' => '456', 'ad_name' => 'Synthetic ad', 'campaign_name' => 'Synthetic campaign' } }
    let(:event) do
      LeadAcquisitionScopeEvent.create!(scope_key: 'client:cra', contact_id: SecureRandom.uuid, source: 'ctwa',
                                        source_key: 'renewal', signal: {}, occurred_at: Time.current, received_at: Time.current)
    end
    let!(:match) { CraTrackingAdMatch.create!(ad: ad, scope_event: event) }

    before do
      ad.finish!(ad.claim, status: 'resolved', resolution: names)
      match.update!(projected_at: Time.current)
    end

    it 'looks the ad up again after a day, without unresolving it meanwhile' do
      expect(described_class.due).to be_empty

      travel 25.hours do
        expect(described_class.due).to include(ad)
        expect(ad.claim).to be_present
        expect(ad.reload).to have_attributes(status: 'resolved', resolution: names)
        expect(described_class.due).to be_empty
      end
    end

    it 'projects the cards again only when what Meta returns changed' do
      travel 25.hours do
        ad.finish!(ad.claim, status: 'resolved', resolution: names)
      end
      expect(match.reload.projected_at).to be_present

      travel 50.hours do
        ad.finish!(ad.claim, status: 'resolved', resolution: names.merge('ad_name' => 'Renamed ad'))
      end
      expect(ad.reload.resolution['ad_name']).to eq('Renamed ad')
      expect(match.reload.projected_at).to be_nil
    end

    it 'keeps the last names when a renewal fails and tries again later' do
      ad.update!(attempt_count: 169)
      travel 25.hours do
        ad.finish!(ad.claim, status: 'forbidden')

        expect(ad.reload).to have_attributes(status: 'resolved', resolution: names)
        expect(ad.resolved_at).to be_present
        expect(ad.next_attempt_at).to be > Time.current
        expect(match.reload.projected_at).to be_present
      end

      travel 27.hours do
        expect(described_class.due).to include(ad)
      end
    end
  end
end

