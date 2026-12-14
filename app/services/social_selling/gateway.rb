# Cliente HTTP do instagram-gateway (homelab, IP residencial): o navegador real que lê seguidores, lê perfis e manda a
# primeira DM do @incon.vendas sob comando da Evo (design de 10/12/2026, seção 5.1; contrato no README do serviço
# evo-crm/services/instagram-gateway). Endereço e token só no SERVIDOR (web + sidekiq), nunca na tela:
#   SOCIAL_SELLING_GATEWAY_URL   origem HTTPS do gateway (ex.: https://ig-gateway.exemplo.com), sem usuário/senha,
#                                query ou fragmento. É o único destino que recebe o Bearer: a config da caixa não
#                                redireciona o token (revisão do PR #84). Ausente ou inválida = gateway não configurado.
#   SOCIAL_SELLING_GATEWAY_TOKEN Bearer do gateway; nunca em log nem em resposta da API.
#
# Erros viram exceções com o código do gateway:
#   Blocked (423 sessao_bloqueada, com motivo) -> pausar aberturas pelo navegador e avisar;
#   Busy (409 ocupado) -> tentar no próximo ciclo;
#   NotFound (404 perfil_nao_encontrado);
#   Unavailable (conexão recusada, timeout de conexão, 5xx/530: homelab suspenso 01-05 h ou fora) -> estado normal;
#   Uncertain (timeout de LEITURA ou 5xx num POST, inclusive 502 do Cloudflare: o pedido pode ter chegado; repetir a
#     mesma chave é seguro);
#   KeyReused (422 idempotency_key_reutilizada: a chave já foi usada com outro texto, ou seja, já houve envio com ela);
#   Error (401, outros 422 e o resto: configuração ou bug).
class SocialSelling::Gateway
  class Error < StandardError
    attr_reader :code, :http_status

    def initialize(code, http_status: nil, message: nil)
      @code = code.to_s
      @http_status = http_status
      super(message || @code)
    end
  end

  class Blocked < Error
    attr_reader :motivo

    def initialize(motivo, http_status: 423)
      @motivo = motivo.presence || 'sessao_bloqueada'
      super('sessao_bloqueada', http_status: http_status, message: "sessao_bloqueada: #{@motivo}")
    end
  end

  class Busy < Error; end
  class NotFound < Error; end
  class Unavailable < Error; end
  class Uncertain < Error; end
  class KeyReused < Error; end

  OPEN_TIMEOUT = 10
  READ_TIMEOUT = 60
  FOLLOWERS_TIMEOUT = 600 # ~30 s para 150 seguidores; teto generoso para listas grandes
  MESSAGE_TIMEOUT = 200   # README: POST /messages leva 30-120 s; usar >= 180 s
  THREADS_TIMEOUT = 600   # lista de conversas do Direct: rola a caixa de entrada inteira (~5 conversas por página)
  THREAD_TIMEOUT = 150    # histórico de uma conversa (abre e rola para cima)

  def self.token
    ENV.fetch('SOCIAL_SELLING_GATEWAY_TOKEN', '').presence
  end

  # Origem autorizada (URI) lida de SOCIAL_SELLING_GATEWAY_URL, ou nil se ausente/inválida: só https, com host, sem
  # credenciais, query ou fragmento.
  def self.base_uri
    raw = ENV.fetch('SOCIAL_SELLING_GATEWAY_URL', '').to_s.strip.chomp('/')
    return if raw.blank?

    uri = URI.parse(raw)
    return unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?

    uri
  rescue URI::InvalidURIError
    nil
  end

  def self.base_url
    base_uri&.to_s
  end

  # O argumento (configuração da caixa) é mantido por compatibilidade: o destino vem só do servidor.
  def self.configured?(_setting = nil)
    token.present? && base_uri.present?
  end

  def initialize(setting)
    @setting = setting
  end

  def configured?
    self.class.configured?(@setting)
  end

  # {session: ok|login_necessario|bloqueada, account, ds_user_id, busy, checked_at, motivo?, blocked_at?} (nunca 423)
  def status
    request(:get, '/status')
  end

  # Força a checagem e libera o bloqueio se a página estiver ok ("Já resolvi, retomar"). Resposta = /status.
  def confirm_session
    request(:post, '/session/confirm')
  end

  # {count, complete, motivo?, followers: [{username, full_name, is_private, profile_pic_url}], read_at}
  # complete false (teto_atingido | paginacao_interrompida) = leitura parcial: a Evo não conclui a importação.
  def followers
    request(:get, '/followers', read_timeout: FOLLOWERS_TIMEOUT)
  end

  # Formato do business_discovery + is_private; imagens já como data: URL.
  def profile(username)
    request(:get, "/profiles/#{ERB::Util.url_encode(username.to_s)}")
  end

  # Conversas existentes no Direct (caixa de entrada + solicitações), sem abrir nenhuma:
  # {count, complete, motivo?, threads: [{username, full_name, thread_key, thread_id, folder, is_group, last_activity_at}]}
  def threads(max: 2000)
    request(:get, "/threads?max=#{max.to_i}", read_timeout: THREADS_TIMEOUT)
  end

  # Histórico de uma conversa (do mais antigo ao mais novo): {username, thread_key, count, complete, opened,
  # messages: [{id, direction: entrada|saida, kind, text, sent_at}]}. NotFound = sem conversa no Direct.
  def thread(username, thread_key: nil, limit: 50)
    query = URI.encode_www_form({ limit: limit.to_i, thread_key: thread_key.presence }.compact)
    request(:get, "/threads/#{ERB::Util.url_encode(username.to_s)}?#{query}", read_timeout: THREAD_TIMEOUT)
  end

  # {status: enviado|nao_enviado|incerto, thread_id?, motivo?}. Repetir a mesma chave nunca reenvia.
  def send_message(username:, text:, idempotency_key:)
    request(:post, '/messages', body: { username: username, text: SocialSelling::PlainText.clean(text), idempotency_key: idempotency_key.to_s },
                                read_timeout: MESSAGE_TIMEOUT)
  end

  private

  def request(verb, path, body: nil, read_timeout: READ_TIMEOUT)
    base = self.class.base_uri
    raise Error, 'gateway_nao_configurado' unless base && self.class.token.present?

    uri = URI.parse("#{base.to_s.chomp('/')}#{path}")
    # defesa extra: o Bearer só sai para a origem autorizada, por HTTPS
    raise Error, 'gateway_destino_recusado' unless uri.is_a?(URI::HTTPS) && uri.host == base.host && uri.port == base.port

    req = (verb == :post ? Net::HTTP::Post : Net::HTTP::Get).new(uri)
    req['Authorization'] = "Bearer #{self.class.token}"
    req['Accept'] = 'application/json'
    if body
      req['Content-Type'] = 'application/json'
      req.body = body.to_json
    end
    release_db_connection
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: OPEN_TIMEOUT,
                                              read_timeout: read_timeout) { |http| http.request(req) }
    handle(res, verb)
  rescue Net::OpenTimeout, SocketError, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH => e
    raise Unavailable, "homelab_indisponivel_#{e.class.name.demodulize.underscore}" # o pedido não chegou
  rescue Net::ReadTimeout, Errno::ECONNRESET, EOFError => e
    code = "sem_resposta_#{e.class.name.demodulize.underscore}"
    raise(verb == :post ? Uncertain.new(code) : Unavailable.new(code))
  end

  # Produção, 10/12/2026: o GET /followers leva ~1 min e a conexão do Postgres parada esse tempo caía
  # (PQconsumeInput() SSL SYSCALL error: EOF) na primeira gravação depois da resposta. Fora de transação, devolve a
  # conexão ao pool antes de esperar o gateway: no próximo uso o Rails a confere (verify!) e reconecta se caiu.
  def release_db_connection
    pool = ActiveRecord::Base.connection_pool
    return unless pool.active_connection?
    return if pool.connection.transaction_open?

    pool.release_connection
  end

  def handle(res, verb)
    body = parse(res.body)
    status = res.code.to_i
    return body if status == 200

    code = body['erro'].presence || "http_#{status}"
    case status
    when 423 then raise Blocked, body['motivo']
    when 409 then raise Busy.new(code, http_status: status)
    when 404 then raise NotFound.new(code, http_status: status)
    when 422
      raise KeyReused.new(code, http_status: status) if code == 'idempotency_key_reutilizada'

      raise Error.new(code, http_status: status)
    when 500..599
      # 5xx do próprio gateway num POST pode ter acontecido depois do envio; 521-523/530 do Cloudflare = o pedido não
      # chegou ao homelab. 502 do cloudflared também sai quando a conexão com o gateway cai no meio do pedido: num POST
      # é incerto (a mesma chave é repetida), num GET é homelab fora.
      unreachable = [521, 522, 523, 530]
      unreachable << 502 unless verb == :post
      raise Unavailable.new("homelab_#{status}", http_status: status) if unreachable.include?(status) && body['erro'].blank?

      raise(verb == :post ? Uncertain.new(code, http_status: status) : Unavailable.new(code, http_status: status))
    else raise Error.new(code, http_status: status)
    end
  end

  def parse(raw)
    data = JSON.parse(raw.to_s)
    data.is_a?(Hash) ? data : {}
  rescue JSON::ParserError
    {}
  end
end
