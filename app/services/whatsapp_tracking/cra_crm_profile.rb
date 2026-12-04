# frozen_string_literal: true

require 'digest'
require 'openssl'

module WhatsappTracking
  # Hashed matching data of a qualified contact for a CRM event. Only contact
  # identifiers: nothing from the conversation or the qualification answers.
  class CraCrmProfile
    PROFILE_NAME = /\A\p{L}[\p{L}\p{M}]*(?:[ '’-]\p{L}[\p{L}\p{M}]*)*\z/
    STATES_BY_AREA_CODE = {
      'sp' => 11..19, 'rj' => [21, 22, 24], 'es' => [27, 28], 'mg' => [31, 32, 33, 34, 35, 37, 38],
      'pr' => 41..46, 'sc' => [47, 48, 49], 'rs' => [51, 53, 54, 55], 'df' => [61], 'go' => [62, 64], 'to' => [63],
      'mt' => [65, 66], 'ms' => [67], 'ac' => [68], 'ro' => [69], 'ba' => [71, 73, 74, 75, 77], 'se' => [79],
      'pe' => [81, 87], 'al' => [82], 'pb' => [83], 'rn' => [84], 'ce' => [85, 88], 'pi' => [86, 89],
      'pa' => [91, 93, 94], 'am' => [92, 97], 'rr' => [95], 'ap' => [96], 'ma' => [98, 99]
    }.each_with_object({}) { |(state, codes), map| codes.each { |code| map[code.to_s] = state } }.freeze

    def initialize(contact:, secret:)
      @contact = contact
      @secret = secret
    end

    def attribution(proof)
      phone = @contact.phone_number.to_s.delete_prefix('+')
      first_name, last_name = name_parts
      {
        action_source: 'system_generated', phone: phone,
        ads_consent: proof[:ads_consent] == true,
        ad_referral_verified: proof[:action_source] == 'business_messaging' || proof[:ad_referral_verified] == true,
        external_id: proof[:visitor_id] ? Digest::SHA256.hexdigest("cra:#{proof[:visitor_id]}") : OpenSSL::HMAC.hexdigest('SHA256', @secret, phone),
        fbp: proof[:fbp], fbc: proof[:fbc],
        profile_first_name_hash: hashed(first_name), profile_last_name_hash: hashed(last_name),
        email_hash: hashed(@contact.email.to_s.strip.downcase),
        state_hash: hashed(phone.start_with?('55') ? STATES_BY_AREA_CODE[phone[2, 2]] : nil),
        country_hash: hashed(phone.start_with?('55') ? 'br' : nil)
      }.compact
    end

    # The WhatsApp profile name, only when it reads like a person's name.
    def name_parts
      name = @contact.additional_attributes&.fetch(Whatsapp::ContactIdentitySync::PUSH_NAME_KEY, nil)
      return [] unless name.is_a?(String)

      name = name.strip
      return [] unless name.length.between?(2, 80) && PROFILE_NAME.match?(name) && !Whatsapp::ContactIdentitySync.placeholder_name?(name)

      words = name.split.map { |word| word.unicode_normalize(:nfc).downcase.gsub(/[^\p{L}\p{M}]/, '') }
      first = words.first if words.first.length >= 2
      last = words.last if words.size > 1 && words.last.length >= 2
      [first, last]
    end

    private

    def hashed(value)
      Digest::SHA256.hexdigest(value) if value.present?
    end
  end
end
