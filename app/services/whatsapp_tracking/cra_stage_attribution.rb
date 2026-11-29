# frozen_string_literal: true

module WhatsappTracking
  # A stage change carries no signal of its own. The attribution of the card is
  # whatever is already proven about the contact, which is not necessarily their
  # first contact: an organic one can be followed by an ad, and acquisitions
  # older than this module are only proven by their enrichment.
  class CraStageAttribution
    def initialize(inbox_id:, contact:, acquisition:)
      @inbox_id = inbox_id
      @contact = contact
      @acquisition = acquisition
    end

    # Yields each candidate signal, strongest first, until one can be attributed.
    def call(&attribute)
      from(enrichment_signals, &attribute) || from(acquisition_signals, &attribute) ||
        from(message_signals, &attribute) || quarantined_ad_referral
    end

    private

    def from(signals, &attribute)
      signals.lazy.filter_map(&attribute).first
    end

    def enrichments(status)
      return LeadAcquisitionEnrichment.none unless @acquisition

      LeadAcquisitionEnrichment.where(scope_event_id: @acquisition.id, status: status).order(revision: :desc)
    end

    def enrichment_signals
      enrichments('applied').filter_map { |row| enrichment_signal(row.payload) }
    end

    def enrichment_signal(payload)
      case payload['source']
      when 'ctwa'
        payload.slice('instance_id', 'ctwa_clid', 'occurred_at').merge('tracking_click_verified' => true)
      when 'website'
        payload.slice('visitor_id', 'occurred_at') if payload['provider_message_id'].present? && payload['site_event_id'].present?
      end
    end

    def acquisition_signals
      @acquisition&.message_id ? [@acquisition.signal] : []
    end

    def message_signals
      inbound.filter_map { |message| message.content_attributes['lead_acquisition'] }
    end

    def inbound
      @inbound ||= Message.joins(:conversation)
                          .where(inbox_id: @inbox_id, message_type: :incoming, conversations: { contact_id: @contact.id })
                          .reorder(:created_at, :id).to_a
    end

    # The enrichment worker quarantines an ad referral without click when the
    # first contact carried no signal. The legacy sender only emits one after
    # resolving the ad in the CRA account, so it stands as proof when it names a
    # message this contact really sent from that ad.
    def quarantined_ad_referral
      proven = enrichments('review').where(error_code: 'identity_conflict').any? do |row|
        payload = row.payload
        payload['source'] == 'chat' && payload['visitor_id'].blank? && payload['source_id'].present? &&
          payload['instance_id'] == LeadAutomations::CraAcquisition::INSTANCE_ID && sent_from_ad?(payload)
      end
      { action_source: 'chat', ad_referral_verified: true } if proven
    end

    def sent_from_ad?(payload)
      message_signals.any? do |signal|
        signal.values_at('provider_message_id', 'source_id') == payload.values_at('provider_message_id', 'source_id')
      end
    end
  end
end
