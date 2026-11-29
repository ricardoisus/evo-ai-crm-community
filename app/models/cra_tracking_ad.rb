# frozen_string_literal: true

class CraTrackingAd < ApplicationRecord
  # `forbidden` and `not_found` also follow an expired or under-permissioned read
  # token, so they stay in the backoff queue instead of ending the lookup.
  OPEN_STATUSES = %w[pending retry resolving forbidden not_found].freeze
  # About a week at the longest wait; a new referral starts the lookup again.
  MAX_ATTEMPTS = 170
  # Names change in the ads account. A resolved ad stays resolved while it is
  # looked up again, so attribution never depends on the renewal succeeding.
  RENEW_AFTER = 24.hours

  scope :due, -> { where(status: OPEN_STATUSES + ['resolved']).where(next_attempt_at: ..Time.current) }

  def self.cooling_down?
    where('cooldown_until > ?', Time.current).exists?
  end

  def self.referenced!(ad_id)
    ad = create_or_find_by!(ad_id: ad_id) { |row| row.next_attempt_at = Time.current }
    ad.update!(status: 'pending', attempt_count: 0, next_attempt_at: Time.current) if ad.status == 'abandoned'
    ad
  end

  def claim
    with_lock do
      next unless (OPEN_STATUSES.include?(status) || status == 'resolved') && next_attempt_at <= Time.current

      update!(status: status == 'resolved' ? status : 'resolving', attempt_count: attempt_count + 1,
              next_attempt_at: 2.minutes.from_now)
      attempt_count
    end
  end

  def finish!(attempt, result)
    with_lock do
      next unless %w[resolving resolved].include?(status) && attempt == attempt_count

      cooldown_until = result[:cooldown] ? 15.minutes.from_now : nil
      next resolved!(result.fetch(:resolution, {}), cooldown_until) if result.fetch(:status) == 'resolved'

      retry_at = (2**[attempt, 6].min).minutes.from_now
      # A failed renewal keeps the names of the last answer.
      next update!(cooldown_until: cooldown_until, next_attempt_at: retry_at) if status == 'resolved'

      outcome = result.fetch(:status)
      outcome = 'abandoned' if OPEN_STATUSES.include?(outcome) && attempt >= MAX_ATTEMPTS
      update!(status: outcome, resolution: {}, resolved_at: nil, cooldown_until: cooldown_until, next_attempt_at: retry_at)
    end
  end

  private

  def resolved!(answer, cooldown_until)
    renamed = status == 'resolved' && resolution != answer
    update!(status: 'resolved', resolution: answer, resolved_at: Time.current, attempt_count: 0,
            cooldown_until: cooldown_until, next_attempt_at: RENEW_AFTER.from_now)
    # The cards already showing the old names are projected again.
    CraTrackingAdMatch.where(ad_id: id).update_all(projected_at: nil, updated_at: Time.current) if renamed
  end
end
