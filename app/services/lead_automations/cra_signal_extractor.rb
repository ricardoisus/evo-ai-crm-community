module LeadAutomations
  class CraSignalExtractor
    DEVICES = %w[android ios web desktop].freeze
    CLICK_APP = /\A[a-z_]{1,30}\z/
    MAX_CLICK_DELAY = 30.days.to_i
    AD_HOSTS = %w[fb.me facebook.com instagram.com].freeze

    def self.call(raw, inbox:, params:)
      raw = raw.deep_stringify_keys
      # LID has a separately delivered phone JID. Never treat the LID as a phone.
      if raw.dig('key', 'remoteJid').to_s.end_with?('@lid') && raw.dig('key', 'remoteJidAlt').to_s.match?(/\A\d{7,15}@s\.whatsapp\.net\z/)
        raw = raw.deep_dup
        raw['key']['remoteJid'] = raw['key']['remoteJidAlt']
      end
      message = unwrap(raw['message'] || {})
      context = merged_context(raw, message)
      base = SignalExtractor.call(raw.merge('contextInfo' => context), inbox: inbox, instance_name: params[:instance], envelope_type: params[:type])
      return unless base
      ad = context['externalAdReply'].is_a?(Hash) ? context['externalAdReply'] : {}
      if base[:source] == 'ctwa' && WhatsappTracking::MetaEvent::CLICK_ID.match?(base[:signal]['ctwa_clid'])
        base[:signal]['tracking_click_verified'] = true
      end
      base[:signal].merge!(ad_fields(ad))
      source_type = ad['sourceType'] || ad['source_type']
      base[:signal]['tracking_ad_referral'] = true if source_type == 'ad' && /\A[0-9]{1,30}\z/.match?(base[:signal]['source_id'])
      # Some phones send only the conversion context, without the ad referral.
      base[:signal]['tracking_ad_entry'] = true if context['conversionSource'] == 'FB_Ads' || context['entryPointConversionSource'] == 'ctwa_ad'
      click = source_type == 'ad' ? click_signals(raw, context, ad) : {}
      base[:signal]['click'] = click if click.any?
      base[:signal]['instance_id'] = CraAcquisition::INSTANCE_ID
      base[:signal]['provider_message_id'] = raw.dig('key', 'id')
      text = message['conversation'] || message.dig('extendedTextMessage', 'text') ||
             %w[imageMessage videoMessage documentMessage].filter_map { |type| message.dig(type, 'caption') }.first
      tracking = WhatsappTracking::JourneyMarker.decode(text)
      base[:signal]['visitor_id'] = tracking[:visitor_id] if tracking[:tracking] == :journey
      base
    end

    # Same acceptance rules as the legacy system, so a card gets the same values.
    def self.ad_fields(ad)
      id = ad['sourceId'] || ad['source_id']
      {
        'source_id' => (id if id.is_a?(String) && WhatsappTracking::CraAdClient::ID.match?(id)),
        'source_url' => ad_link(ad['sourceUrl'] || ad['source_url']),
        'headline' => title(ad['title'] || ad['headline'])
      }.compact
    end

    # Only links to Meta, reduced to origin and path: the query identifies the click.
    def self.ad_link(value)
      return unless value.is_a?(String)

      path = value.strip.split(/[?#]/, 2).first.to_s
      uri = URI.parse(path.gsub(/[^\x21-\x7e]/) { |char| char.bytes.map { |byte| format('%%%02X', byte) }.join })
      return unless uri.is_a?(URI::HTTPS) && uri.userinfo.nil?

      host = uri.host.to_s.downcase
      return unless AD_HOSTS.any? { |allowed| host == allowed || host.end_with?(".#{allowed}") }

      port = ":#{uri.port}" unless uri.port == uri.default_port
      "https://#{host}#{port}#{uri.path.presence || '/'}".first(2048)
    rescue URI::Error
      nil
    end

    # 255 UTF-16 units, the length the legacy system measured; never bytes.
    def self.title(value)
      return unless value.is_a?(String) && value.strip.present? && !value.match?(/[\u0000-\u001f\u007f]/)

      value if value.encode(Encoding::UTF_16LE).bytesize <= 510
    end

    # Non-identifying facts about the click on the ad, under the names the card
    # shows. `source` of the provider message is the system of the device.
    def self.click_signals(raw, context, ad)
      device = raw['source'].to_s.downcase
      app = ad['sourceApp'].presence || context['entryPointConversionApp']
      delay = context['conversionDelaySeconds']
      delay = context['entryPointConversionDelaySeconds'] if delay.nil?
      {
        'device_os' => (device if DEVICES.include?(device)),
        'click_app' => (app if app.is_a?(String) && CLICK_APP.match?(app)),
        'click_delay_seconds' => whole_seconds(delay),
        'media_type' => { 1.0 => 'image', 2.0 => 'video' }[number(ad['mediaType'])]
      }.compact
    end

    def self.whole_seconds(value)
      seconds = number(value)
      seconds.to_i.to_s if seconds && (seconds % 1).zero? && seconds.between?(0, MAX_CLICK_DELAY)
    end

    def self.number(value)
      Float(value, exception: false) if value.is_a?(Numeric) || value.is_a?(String)
    end

    def self.unwrap(message)
      5.times do
        wrapper = SignalExtractor::WRAPPERS.find { |k| message[k].is_a?(Hash) }
        break unless wrapper
        message = message.dig(wrapper, 'message') || {}
      end
      message
    end

    # The provider can split the context between the message and the envelope.
    # Same precedence as the previous system: the envelope wins.
    def self.merged_context(raw, message)
      typed = SignalExtractor::TYPES.filter_map { |k| message.dig(k, 'contextInfo') }.first
      [message['contextInfo'], typed, raw['contextInfo']].grep(Hash).reduce({}, :merge)
    end
    private_class_method :ad_fields, :ad_link, :title, :click_signals, :whole_seconds, :number, :unwrap, :merged_context
  end
end
