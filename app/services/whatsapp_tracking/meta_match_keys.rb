# frozen_string_literal: true

require 'digest'
require 'ipaddr'
require 'openssl'
require 'uri'

module WhatsappTracking
  class MetaMatchKeys
    PROFILE_NAME = /\A\p{L}[\p{L}\p{M}]*(?:[ '’-]\p{L}[\p{L}\p{M}]*)*\z/

    def initialize(contact:, secret:, attribution:)
      @contact = contact
      @secret = secret
      @attribution = attribution
    end

    def to_h
      identity.merge(location).transform_values { |value| Digest::SHA256.hexdigest(value) }
              .merge(external_id: OpenSSL::HMAC.hexdigest('SHA256', @secret, "cra:contact:#{@contact.id}"))
    end

    private

    def identity
      name = [@contact.name, @contact.additional_attributes&.dig(Whatsapp::ContactIdentitySync::PUSH_NAME_KEY)]
             .map { |value| value.to_s.strip }.find { |value| real_name?(value) }
      first, last = name.to_s.split(' ', 2)
      email = @contact.email.to_s.strip.downcase
      { fn: compact_match(first), ln: compact_match(last),
        em: (email if URI::MailTo::EMAIL_REGEXP.match?(email)) }.compact
    end

    def real_name?(name)
      name.length.between?(2, 100) && PROFILE_NAME.match?(name) && !Whatsapp::ContactIdentitySync.placeholder_name?(name)
    end

    def location
      return {} unless @attribution[:action_source] == 'website' && @attribution[:ads_consent] == true

      ip = @attribution[:client_ip_address]
      return {} if ip.blank? || !File.file?(GeocoderConfiguration::LOOK_UP_DB)

      geo = local_lookup(ip)
      return {} unless geo

      { ct: compact_match(geo.city), st: compact_match(geo.state_code),
        country: compact_match(geo.country_code), zp: compact_match(geo.postal_code) }.compact
    rescue StandardError => e
      Rails.logger.warn("[WHATSAPP_TRACKING] geo_lookup_failed error=#{e.class}")
      {}
    end

    def local_lookup(ip)
      address = IPAddr.new(ip).native
      return if address.private? || address.loopback? || address.link_local?

      Geocoder.search(address.to_s, ip_lookup: :geoip2).first
    end

    def compact_match(value)
      value.to_s.unicode_normalize(:nfd).downcase.gsub(/[^a-z0-9]/, '').presence
    end
  end
end
