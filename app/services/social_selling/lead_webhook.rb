# Webhook do lead do Social Selling (n8n da Incon, fluxo xsiNL024qAbZmSei "[Instagram] Lead social selling"): o mesmo
# caminho do formulário /social (n8n -> fila -> Clint -> score -> aviso ao SDR), origem Form2026_020.
#
# Endereço e token só no servidor, em env: SOCIAL_SELLING_LEAD_WEBHOOK_URL e SOCIAL_SELLING_LEAD_WEBHOOK_TOKEN
# (header X-Evo-Token; os mesmos valores de credenciais/Incon/n8n-lead-social.env).
#   lead:            { nome, instagram, segmento, whatsapp, email, nota, conversation_id, teste }
#   e-mail depois:   { acao: 'atualizar_email', whatsapp, email, conversation_id, teste } -> o n8n acha o contato na Clint
#                    pelo telefone e grava o e-mail (sem criar lead novo).
# teste: true -> o n8n devolve o que faria e não envia nada à Clint/SDR.
#
# Novas tentativas (etapa 11, 10/12/2026): os containers do Swarm às vezes travam no TLS com o n8n. Para não criar dois
# negócios na Clint (o fluxo do n8n não deduplica), o resultado diz se é seguro repetir:
#   retryable: true  -> a requisição NÃO saiu: falha ao abrir a conexão ou no TLS (fase Net::HTTP#start), ou o servidor
#                       recusou antes de processar (429, 502, 503).
#   uncertain: true  -> a requisição saiu e a resposta se perdeu (ReadTimeout, conexão caída, 500, 504): pode ter
#                       chegado. Quem chama não repete o lead novo e pede conferência na Clint.
class SocialSelling::LeadWebhook
  URL_ENV = 'SOCIAL_SELLING_LEAD_WEBHOOK_URL'.freeze
  TOKEN_ENV = 'SOCIAL_SELLING_LEAD_WEBHOOK_TOKEN'.freeze
  OPEN_TIMEOUT = 15 # conexão + TLS
  TIMEOUT = 40 # acima dos 30 s que o n8n espera pelo webhook do /social: resposta lenta não vira "incerto"
  RETRYABLE_STATUS = [429, 502, 503].freeze
  # Erros de rede que só acontecem antes de a requisição sair (com WebMock aparecem na fase da requisição).
  CONNECT_ERRORS = [Net::OpenTimeout, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, SocketError].freeze

  Result = Struct.new(:ok, :code, :body, :retryable, :uncertain, keyword_init: true) do
    def initialize(**attrs)
      super(**attrs)
      self.retryable = retryable == true
      self.uncertain = uncertain == true
      self.body ||= {}
    end
  end

  def self.configured?
    ENV[URL_ENV].to_s.start_with?('https://') && ENV[TOKEN_ENV].present?
  end

  def self.retryable_status?(code)
    RETRYABLE_STATUS.include?(code.to_i)
  end

  def post(payload)
    return Result.new(ok: false, code: 'nao_configurado') unless self.class.configured?

    uri = URI.parse(ENV.fetch(URL_ENV))
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == 'https'
    http.open_timeout = OPEN_TIMEOUT
    http.read_timeout = TIMEOUT
    http.write_timeout = TIMEOUT
    begin
      http.start
    rescue StandardError => e
      return Result.new(ok: false, code: code_for(e), retryable: true) # nada saiu
    end

    response = send_request(http, uri, payload)
    return response if response.is_a?(Result)

    parse(response)
  ensure
    http.finish if http&.started?
  end

  private

  def send_request(http, uri, payload)
    request = Net::HTTP::Post.new(uri.request_uri, 'Content-Type' => 'application/json', 'X-Evo-Token' => ENV.fetch(TOKEN_ENV),
                                                   'User-Agent' => 'evo-crm-social-selling/1')
    request.body = payload.compact.to_json
    http.request(request)
  rescue *CONNECT_ERRORS => e
    Result.new(ok: false, code: code_for(e), retryable: true)
  rescue StandardError => e
    Result.new(ok: false, code: code_for(e), uncertain: true) # pode ter chegado: não repetir
  end

  def parse(response)
    code = response.code.to_i
    body = begin
      parsed = JSON.parse(response.body.to_s)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end
    return Result.new(ok: true, code: "http_#{code}", body: body) if code.between?(200, 299) && body['ok'] != false

    retryable = self.class.retryable_status?(code)
    Result.new(ok: false, code: body['motivo'].presence || "http_#{code}", body: body, retryable: retryable,
               uncertain: !retryable && code >= 500)
  end

  def code_for(error)
    error.class.name.demodulize.underscore
  end
end
