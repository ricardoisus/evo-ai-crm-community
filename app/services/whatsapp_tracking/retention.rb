# frozen_string_literal: true

module WhatsappTracking
  # Same windows as the legacy CRA maintenance. Delivery rows stay as the
  # deduplication identity; only their personal data expires.
  class Retention
    SITE_EVENTS = 180.days
    CANDIDATES = 90.days
    INTAKE_RECEIPTS = 720.days
    VISITOR_BATCH = 100

    def self.call
      new.call
    end

    def call
      WhatsappTrackingDelivery.purge_expired!
      CraTrackingSiteVisitor.where(expires_at: ..Time.current).order(:expires_at).limit(VISITOR_BATCH).each { |visitor| forget(visitor) }
      CraTrackingSiteEvent.where(created_at: ..SITE_EVENTS.ago).delete_all
      CraTrackingSiteEvent.where(occurred_at: ..90.days.ago)
                          .where("last_touch ? 'client_user_agent' OR last_touch ? 'client_ip_address'")
                          .update_all("last_touch = last_touch - 'client_user_agent' - 'client_ip_address'")
      CraTrackingCandidate.where(created_at: ..CANDIDATES.ago).delete_all
      CraTrackingIntakeReceipt.where(created_at: ..INTAKE_RECEIPTS.ago).delete_all
    rescue StandardError => e
      # Runs ahead of the sweep, which must still dispatch.
      Rails.logger.warn("[WHATSAPP_TRACKING] retention_failed error=#{e.class}")
    end

    private

    # A delivery detached from its visitor is no longer checked for consent, so
    # whatever could still be sent is cancelled first.
    def forget(visitor)
      CraTrackingSiteVisitor.transaction do
        LeadAutomations::CraAcquisition.lock("native:visitor:#{visitor.visitor_key}")
        visitor.lock!
        next unless visitor.expires_at <= Time.current

        deliveries = WhatsappTrackingDelivery.where(consent_visitor_id: visitor.id)
        next if deliveries.exists?(status: 'sending')

        WhatsappTrackingDelivery.cancel_visitor!(visitor.id)
        deliveries.update_all(consent_visitor_id: nil, updated_at: Time.current)
        visitor.destroy!
      end
    end
  end
end
