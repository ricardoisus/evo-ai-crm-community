module LeadAutomations
  class SignalExtractor
    WRAPPERS = %w[ephemeralMessage viewOnceMessage viewOnceMessageV2 viewOnceMessageV2Extension documentWithCaptionMessage].freeze
    TYPES = %w[extendedTextMessage imageMessage videoMessage audioMessage documentMessage].freeze

    def self.call(raw, inbox:, instance_name:, envelope_type: nil)
      return unless raw.is_a?(Hash)
      r = raw.deep_stringify_keys
      return unless r.dig('key', 'fromMe') == false && r.dig('key', 'id').is_a?(String) && r.dig('key', 'id').present?
      return unless r.dig('key', 'remoteJid').to_s.match?(/\A\d{7,15}@s\.whatsapp\.net\z/)
      return if envelope_type == 'append' || r['type'] == 'append'
      return unless instance_name == inbox.channel.provider_config['instance_name']
      stamp = Float(r['messageTimestamp'], exception: false)
      return unless stamp && stamp.finite? && stamp.positive?
      stamp /= 1000 if stamp > 10**12
      occurred = Time.at(stamp).utc
      return if occurred > Time.current + 60.seconds
      message = r['message'] || {}
      5.times do
        wrapper = WRAPPERS.find { |key| message[key].is_a?(Hash) }
        break unless wrapper
        message = message.dig(wrapper, 'message') || {}
      end
      return if message.key?('reactionMessage') || message.key?('protocolMessage')
      return unless message.key?('conversation') || TYPES.any? { |key| message[key].is_a?(Hash) }
      context = r['contextInfo']
      context = TYPES.filter_map { |key| message.dig(key, 'contextInfo') }.first unless context.is_a?(Hash)
      context ||= {}
      ad = context['externalAdReply'].is_a?(Hash) ? context['externalAdReply'] : {}
      click = ad['ctwaClid'] || ad['ctwaCLID'] || ad['ctwa_clid'] || context['ctwaClid'] || context['ctwa_clid']
      valid = click.is_a?(String) && click.strip.present? && click.length <= 2000
      signal = { 'inbox_id' => inbox.id, 'instance_name' => instance_name }
      signal['ctwa_clid'] = click if valid
      # message_extra stays on the message only (automations); the acquisition event keeps its fixed signal keys.
      { source: valid ? 'ctwa' : 'none', occurred_at: occurred, signal: signal,
        source_key: "evolution:#{inbox.id}:#{r.dig('key', 'id')}",
        message_extra: { 'provider_message_id' => r.dig('key', 'id') }.merge(ad_metadata(ad)) }
    rescue ArgumentError, RangeError
      nil
    end

    # The ad behind a click-to-WhatsApp message (used by automations and to resolve the campaign later).
    # WhatsApp sometimes omits the click ID but keeps the ad reply: the ad id/link still prove the origin.
    def self.ad_metadata(ad)
      meta = {
        'ad_source_id' => ad['sourceId'] || ad['sourceID'] || ad['source_id'],
        'ad_source_url' => ad['sourceUrl'] || ad['sourceURL'] || ad['source_url'],
        'ad_source_type' => ad['sourceType'] || ad['source_type']
      }.select { |_k, v| v.is_a?(String) && v.strip.present? && v.length <= 2000 }
      meta['tracking_ad_referral'] = true if ad.values.any? { |v| v.present? }
      meta
    end
  end
end
