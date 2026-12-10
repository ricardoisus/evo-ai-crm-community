# Webhook do lead do Social Selling (n8n da Incon, fluxo xsiNL024qAbZmSei "[Instagram] Lead social selling"): o mesmo
# caminho do formulário /social (n8n -> fila -> Clint -> score -> aviso ao SDR), origem Form2026_020.
#
# Endereço e token só no servidor, em env: SOCIAL_SELLING_LEAD_WEBHOOK_URL e SOCIAL_SELLING_LEAD_WEBHOOK_TOKEN
# (header X-Evo-Token; os mesmos valores de credenciais/Incon/n8n-lead-social.env).
#   lead:            { nome, instagram, segmento, whatsapp, email, nota, conversation_id, teste }
#   e-mail depois:   { acao: 'atualizar_email', whatsapp, email, conversation_id, teste } -> o n8n acha o contato na Clint
#                    pelo telefone e grava o e-mail (sem criar lead novo).
# teste: true -> o n8n devolve o que faria e não envia nada à Clint/SDR.
class SocialSelling::LeadWebhook
  URL_ENV = 'SOCIAL_SELLING_LEAD_WEBHOOK_URL'.freeze
  TOKEN_ENV = 'SOCIAL_SELLING_LEAD_WEBHOOK_TOKEN'.freeze
  TIMEOUT = 25

  Result = Struct.new(:ok, :code, :body, :retryable, keyword_init: true)

  def self.configured?
    ENV[URL_ENV].to_s.start_with?('https://') && ENV[TOKEN_ENV].present?
  end

  def post(payload)
    return Result.new(ok: false, code: 'nao_configurado', retryable: false) unless self.class.configured?

    response = HTTParty.post(ENV.fetch(URL_ENV), body: payload.compact.to_json, timeout: TIMEOUT,
                                                 headers: { 'Content-Type' => 'application/json', 'X-Evo-Token' => ENV.fetch(TOKEN_ENV),
                                                            'User-Agent' => 'evo-crm-social-selling/1' })
    body = response.parsed_response.is_a?(Hash) ? response.parsed_response : {}
    return Result.new(ok: true, code: "http_#{response.code}", body: body) if response.success? && body['ok'] != false

    Result.new(ok: false, code: body['motivo'].presence || "http_#{response.code}", body: body,
               retryable: response.code.to_i >= 500 || response.code.to_i == 429)
  rescue Net::OpenTimeout, Errno::ECONNREFUSED, SocketError => e
    Result.new(ok: false, code: e.class.name.demodulize.underscore, retryable: true) # nada chegou ao n8n
  rescue Net::ReadTimeout => e
    Result.new(ok: false, code: e.class.name.demodulize.underscore, retryable: false) # pode ter chegado: não repetir
  rescue StandardError => e
    Result.new(ok: false, code: e.class.name.demodulize.underscore, retryable: false)
  end
end
