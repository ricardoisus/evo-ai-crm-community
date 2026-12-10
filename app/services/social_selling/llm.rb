# Chamada de modelo do Social Selling com a chave do PRÓPRIO agente vinculado à caixa.
# O CRM não guarda chave de provedor: POST <outgoing_url do agente>/vetorial/chat (processor, camada Vetorial),
# autenticado com o X-API-Key do agente, como a transcrição de áudio.
class SocialSelling::Llm
  class Error < StandardError; end

  OPEN_TIMEOUT = 10
  READ_TIMEOUT = 90

  # usage da última chamada (formato OpenAI: prompt_tokens, completion_tokens, total_tokens, *_details)
  attr_reader :last_usage

  def initialize(setting)
    @setting = setting
  end

  def available?
    bot = @setting.agent_bot
    bot.present? && bot.outgoing_url.present? && bot.api_key.present?
  end

  # Retorna o texto da resposta; com schema, o Hash já interpretado.
  def chat(messages, schema: nil, name: 'resposta')
    raise Error, 'sem_agente' unless available?

    body = { model: @setting[:model].presence || 'gpt-5.4-mini', messages: messages }
    body[:response_format] = { type: 'json_schema', json_schema: { name: name, strict: true, schema: schema } } if schema
    data = request(body)
    @last_usage = data['usage'].is_a?(Hash) ? data['usage'] : nil
    content = data.dig('choices', 0, 'message', 'content').to_s
    schema ? JSON.parse(content) : content.strip
  rescue JSON::ParserError
    raise Error, 'resposta_invalida'
  end

  private

  def request(body)
    bot = @setting.agent_bot
    uri = URI("#{bot.outgoing_url.to_s.chomp('/')}/vetorial/chat")
    req = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/json', 'X-API-Key' => bot.api_key.to_s)
    req.body = body.to_json
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: OPEN_TIMEOUT,
                                              read_timeout: READ_TIMEOUT) { |http| http.request(req) }
    unless res.is_a?(Net::HTTPSuccess)
      raise Error, "processor_#{res.code}_#{begin
        JSON.parse(res.body)['error']
      rescue StandardError
        'erro'
      end}"
    end

    JSON.parse(res.body)
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED => e
    raise Error, "processor_indisponivel_#{e.class.name.demodulize.underscore}"
  end
end
