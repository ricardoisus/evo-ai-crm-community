# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'

module WhatsappTracking
  class MetaClient
    GRAPH_HOST = 'graph.facebook.com'
    GRAPH_VERSION = 'v25.0'
    MAX_RECEIPT_BYTES = 16_384
    # Meta reports these with HTTP 400 as often as with 401/403/429.
    RATE_LIMIT_CODES = [4, 17, 32, 613, 80_004].freeze
    CREDENTIAL_CODES = [10, 102, 190, *200..299].freeze
    MISSING_PERMISSION_SUBCODE = [100, 33].freeze

    def initialize(dataset_id:, token:)
      raise ArgumentError, 'invalid dataset id' unless /\A[0-9]{1,30}\z/.match?(dataset_id)
      raise ArgumentError, 'missing Meta credential' if token.to_s.empty?

      @uri = URI::HTTPS.build(host: GRAPH_HOST, path: "/#{GRAPH_VERSION}/#{dataset_id}/events")
      @token = token
    end

    # The outbox must claim the event before calling this method.
    def deliver(event, test_code: nil)
      request = Net::HTTP::Post.new(@uri)
      request['Authorization'] = "Bearer #{@token}"
      request['Content-Type'] = 'application/json'
      body = { data: [event] }
      body[:test_event_code] = test_code if test_code
      request.body = JSON.generate(body)

      Net::HTTP.start(@uri.host, @uri.port, nil, use_ssl: true, open_timeout: 5, read_timeout: 10,
                                                              write_timeout: 5, max_retries: 0) do |http|
        parsed_receipt = nil
        http.request(request) { |response| parsed_receipt = parse_response(response) }
        parsed_receipt
      end
    rescue Net::OpenTimeout, SocketError, Errno::ECONNREFUSED
      { status: :retryable, http_status: nil }
    rescue Timeout::Error, IOError, SystemCallError, OpenSSL::SSL::SSLError, Net::ProtocolError
      { status: :uncertain, http_status: nil }
    end

    private

    def parse_response(response)
      http_status = response.code.to_i
      content = String.new
      response.read_body do |chunk|
        return receipt(http_status, {}) if content.bytesize + chunk.bytesize > MAX_RECEIPT_BYTES

        content << chunk
      end
      parsed = JSON.parse(content)
      receipt(http_status, parsed.is_a?(Hash) ? parsed : {})
    rescue JSON::ParserError
      receipt(http_status, {})
    end

    def receipt(http_status, body)
      error = body['error']
      {
        status: disposition(http_status, body),
        http_status: http_status,
        error_code: integer_field(error, 'code'),
        error_subcode: integer_field(error, 'error_subcode')
      }
    end

    def disposition(http_status, body)
      return :accepted if (200..299).cover?(http_status) && body['events_received'] == 1
      return :uncertain if (200..299).cover?(http_status) || http_status == 408 || http_status >= 500

      error_disposition(http_status, body['error'])
    end

    # A refused credential or a rate limit says nothing about the conversion, so
    # neither may drop it the way a rejected payload does.
    def error_disposition(http_status, error)
      code = integer_field(error, 'code')
      return :retryable if http_status == 429 || RATE_LIMIT_CODES.include?(code)
      return :configuration_error if [401, 403].include?(http_status) || CREDENTIAL_CODES.include?(code)
      return :configuration_error if [code, integer_field(error, 'error_subcode')] == MISSING_PERMISSION_SUBCODE

      :rejected
    end

    def integer_field(object, key)
      return unless object.is_a?(Hash)

      value = object[key]
      value if value.is_a?(Integer)
    end
  end
end
