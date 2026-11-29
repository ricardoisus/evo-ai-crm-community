# frozen_string_literal: true

module WhatsappTracking
  # A click-to-WhatsApp message can also carry the website journey marker. Only
  # the campaign parameters of that journey go to the card, and only while the
  # visitor consents to advertising: never pages or browser identifiers.
  class CraAdTouch
    def self.call(signal)
      visitor = visitor_for(signal['visitor_id'])
      return {} unless visitor&.tracking_allowed? && visitor.ads?

      { 'first_touch' => utms(visitor.first_touch), 'last_touch' => utms(visitor.last_touch) }.reject { |_, touch| touch.empty? }
    end

    def self.visitor_for(visitor_id)
      secret = ENV['WHATSAPP_TRACKING_CRA_DEDUP_SECRET']
      return unless secret.present? && JourneyMarker::VISITOR_ID.match?(visitor_id)

      CraTrackingSiteVisitor.find_by(visitor_key: CraSiteIntake.new(secret: secret).visitor_key(visitor_id))
    end

    def self.utms(touch)
      touch.to_h.slice(*CraSiteContract::UTM_KEYS)
    end
    private_class_method :visitor_for, :utms
  end
end
