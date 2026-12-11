# frozen_string_literal: true

module Automations
  module Typebot
    # Pure HTTP + parsing client for the Typebot viewer API. Never logs message text.
    class Client
      # items: the balloons in order, [{ 'kind' => 'text', 'text' => ... } | { 'kind' => 'image', 'url' => ... }].
      # input_kind: 'choice' (options), 'text' (free text the Typebot validates) or nil (end of flow).
      # input_id: id of the Typebot input block; the same id again means the Typebot is repeating the question
      # after an invalid answer (its balloon is then the error message, not the question).
      Step = Struct.new(:session_id, :texts, :commands, :options, :raw_input_type, :items, :input_kind, :input_id) do
        def data
          commands.select { |c| c.first == :data }.to_h { |c| [c[1], c[2]] }
        end

        # `#crm lembrete=<pergunta em tom de conversa>`: how the question reads inside a reminder sentence.
        def reminder_question
          commands.find { |c| c.first == :reminder }&.last
        end
      end

      TIMEOUT = 20
      USER_AGENT = 'EvoCRM-Automations'
      CHOICE_INPUT = 'choice input'
      TEXT_INPUTS = ['text input', 'email input', 'number input', 'phone number input', 'url input', 'date input'].freeze
      DATA_KEY = /\A[\p{L}\p{N}_ ?.\-]{1,80}\z/
      COMMAND_PREFIX = '#crm '

      def initialize(base_url: GlobalConfigService.load('TYPEBOT_VIEWER_URL', 'https://direct.agenciavetorial.com'))
        @base_url = base_url.to_s.chomp('/')
      end

      # prefilled: Typebot variables known before the flow starts (e.g. the name from an earlier session).
      def start(public_id, prefilled = {})
        payload = prefilled.present? ? { prefilledVariables: prefilled } : {}
        data = post("/api/v1/typebots/#{public_id}/startChat", payload)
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
        items = []
        Array(data['messages']).each do |message|
          next unless message.is_a?(Hash)

          if message['type'] == 'image'
            url = message.dig('content', 'url').to_s
            items << { 'kind' => 'image', 'url' => url } if url.start_with?('https://', 'http://')
            next
          end
          next unless message['type'] == 'text'

          kept = []
          balloon_lines(message).each { |line| line.start_with?(COMMAND_PREFIX) ? commands << parse_command(line) : kept << line }
          text = tidy(kept)
          next if text.empty?

          texts << text
          items << { 'kind' => 'text', 'text' => text }
        end
        options, input_type, input_kind = parse_input(data['input'])
        input_id = data['input'].is_a?(Hash) ? data.dig('input', 'id').presence : nil
        Step.new(session_id, texts, commands, options, input_type, items, input_kind, input_id)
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

      # `#crm resultado=<nome>` picks the actions of that result; `#crm dado <campo>=<valor>` stores a field of the
      # lead's registration in the session (never sent to the lead nor logged).
      def parse_command(line)
        body = line.delete_prefix(COMMAND_PREFIX).strip
        return [:human] if body == 'humano'
        return [:result, Regexp.last_match(1)] if body =~ /\Aresultado=([a-z0-9_]{1,40})\z/
        return parse_data(body.delete_prefix('dado ')) if body.start_with?('dado ')
        return [:reminder, body.delete_prefix('lembrete=').strip[0, 300]] if body.start_with?('lembrete=') && body.length > 10

        [:unknown]
      end

      def parse_data(body)
        key, value = body.split('=', 2).map { |part| part.to_s.strip }
        return [:unknown] unless key.to_s.match?(DATA_KEY) && !value.nil?

        [:data, key, value[0, 2000]]
      end

      def parse_input(input)
        return [nil, nil, nil] if input.nil?
        raise Unavailable, 'unsupported typebot input' unless input.is_a?(Hash)
        return [[], input['type'], 'text'] if TEXT_INPUTS.include?(input['type'])
        raise Unavailable, 'unsupported typebot input' unless input['type'] == CHOICE_INPUT

        options = Array(input['items']).map { |item| build_option(item) }
        [options, input['type'], 'choice']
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
