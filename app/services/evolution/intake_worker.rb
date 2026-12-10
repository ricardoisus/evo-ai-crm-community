# frozen_string_literal: true

module Evolution
  # A deployment-local worker consumes individual live messages for an opted-in
  # attached inbox. Delivery happens after the inbox transaction. A failed POST
  # raises so the existing job retries; both consumers deduplicate provider IDs.
  class IntakeWorker
    ENDPOINT = URI('http://evo-intake-worker:8000/events').freeze

    def self.deliver(channel, payload)
      event = payload.with_indifferent_access
      return unless event[:event] == 'messages.upsert' && event[:instance] == channel.provider_config['instance_name']

      data = event[:data]
      return unless data.is_a?(Hash) && data.dig(:key, :id).present? &&
                    data.dig(:key, :remoteJid).to_s.match?(/@(?:s\.whatsapp\.net|lid)\z/)

      timestamp = data[:messageTimestamp].to_i
      timestamp /= 1000 if timestamp > 10**12
      return if timestamp < channel.provider_config.fetch('attachment_started_at').to_i

      # No base64, media URLs, provider headers or credentials in this envelope.
      msg = data[:message] || {}
      reduced = msg.slice(:conversation, :extendedTextMessage, :buttonsResponseMessage, :templateButtonReplyMessage,
                          :listResponseMessage, :interactiveResponseMessage)
      if reduced.empty?
        return if (msg.keys.map(&:to_s) - %w[protocolMessage reactionMessage senderKeyDistributionMessage messageContextInfo]).empty?

        reduced = { otherMessage: true }
      end
      body = { event: event[:event], instance: event[:instance],
               data: data.slice(:key, :messageTimestamp, :contextInfo).merge(message: reduced) }.to_json
      credential = OpenSSL::HMAC.hexdigest('SHA256', channel.provider_config.fetch('attachment_token'), 'intake-worker-v1')
      response = Net::HTTP.start(ENDPOINT.host, ENDPOINT.port, open_timeout: 3, read_timeout: 12) do |http|
        http.post(ENDPOINT.path, body, 'Content-Type' => 'application/json', 'Authorization' => "Bearer #{credential}")
      end
      raise "Intake worker HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    end
  end
end
