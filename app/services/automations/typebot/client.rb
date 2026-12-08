# frozen_string_literal: true

module Automations
  module Typebot
    # Pure HTTP + parsing client for the Typebot viewer API. Never logs message text.
    class Client
      Step = Struct.new(:session_id, :texts, :commands, :options, :raw_input_type)

      TIMEOUT = 20
      USER_AGENT = 'EvoCRM-Automations'
      CHOICE_INPUT = 'choice input'
      COMMAND_PREFIX = '#crm '

      def initialize(base_url: GlobalConfigService.load('TYPEBOT_VIEWER_URL', 'https://direct.agenciavetorial.com'))
        @base_url = base_url.to_s.chomp('/')
      end

      def start(public_id)
        data = post("/api/v1/typebots/#{public_id}/startChat", {})
        build_step(data, data['sessionId'])
      end

      def continue(session_id, text)
        data = post("/api/v1/sessions/#{session_id}/continueChat", { message: { type: 'text', text: text } })
        build_step(data, session_id)
      end

      private

      def post(path, payload)
        response = HTTParty.post(
          "#{@base_url}#{path}",
          body: payload.to_json,
          headers: { 'Content-Type' => 'application/json', 'User-Agent' => USER_AGENT },
          timeout: TIMEOUT, open_timeout: TIMEOUT, read_timeout: TIMEOUT, write_timeout: TIMEOUT
        )
        raise Unavailable, "typebot responded #{response.code}" unless response.code.between?(200, 299)

        parsed = JSON.parse(response.body.to_s)
        raise Unavailable, 'typebot returned an unexpected body' unless parsed.is_a?(Hash)

        parsed
      rescue JSON::ParserError
        raise Unavailable, 'typebot returned invalid JSON'
      rescue Unavailable
        raise
      rescue StandardError => e
        raise Unavailable, "typebot request failed: #{e.class}"
      end

      def build_step(data, session_id)
        texts = []
        commands = []
        Array(data['messages']).each do |message|
          next unless message.is_a?(Hash) && message['type'] == 'text'

          kept = []
          balloon_lines(message).each { |line| line.start_with?(COMMAND_PREFIX) ? commands << parse_command(line) : kept << line }
          text = tidy(kept)
          texts << text unless text.empty?
        end
        options, input_type = parse_input(data['input'])
        Step.new(session_id, texts, commands, options, input_type)
      end

      def balloon_lines(message)
        blocks = message.dig('content', 'richText')
        blocks = [] unless blocks.is_a?(Array)
        blocks.flat_map { |block| flatten(block).split("\n", -1).presence || [''] }.map(&:rstrip)
      end

      # One blank line between paragraphs is kept (the WhatsApp text keeps its spacing); edges and repeats are dropped.
      def tidy(lines)
        lines.chunk_while { |a, b| a.empty? == b.empty? }.flat_map { |run| run.first.empty? ? [''] : run }
             .drop_while(&:empty?).reverse.drop_while(&:empty?).reverse.join("\n")
      end

      def flatten(node)
        case node
        when Array then node.map { |n| flatten(n) }.join
        when Hash then node['text'].is_a?(String) ? node['text'] : flatten(node['children'] || [])
        else ''
        end
      end

      def parse_command(line)
        case line.delete_prefix(COMMAND_PREFIX).strip
        when 'resultado=qualificado' then [:result, 'qualificado']
        when 'resultado=nao_qualificado' then [:result, 'nao_qualificado']
        when 'humano' then [:human]
        else [:unknown]
        end
      end

      def parse_input(input)
        return [nil, nil] if input.nil?
        raise Unavailable, 'unsupported typebot input' unless input.is_a?(Hash) && input['type'] == CHOICE_INPUT

        options = Array(input['items']).map { |item| build_option(item) }
        [options, input['type']]
      end

      # A Typebot option written as "Title | description" carries a row description on WhatsApp lists.
      # `content` keeps the original text: it is what the Typebot flow expects back when the lead chooses it.
      def build_option(item)
        content = item['content'].to_s
        title, description = content.split('|', 2).map(&:strip)
        { 'typebot_id' => item['id'], 'title' => title.to_s, 'description' => description.to_s, 'content' => content }
      end
    end
  end
end
