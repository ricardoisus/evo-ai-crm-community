# Ciclo do Social Selling de uma caixa do Instagram (porta do ciclo.py que rodava no Mac, 09/12/2026).
#
# Um passo (job a cada minuto ou botão "Rodar um passo agora"): sincroniza respostas, faz até 3 triagens e no máximo
# UM envio (follow-up vencido primeiro, depois uma abertura). Salvaguardas: horário comercial (08-21 Brasília),
# intervalo aleatório entre envios, limites diários, nunca 2 aberturas à mesma pessoa, janela de 24 h da Meta
# (a API só envia a quem escreveu nas últimas 24 h: sem janela = abordagem manual pela tela), etiqueta ia-desativada
# respeitada, pausa automática após 3 erros de envio seguidos. Tudo fica registrado nos events do prospect e no
# last_run_result da configuração, visíveis na tela.
#
# Abertura (10/12/2026): 1) conversa com janela aberta -> API oficial; 2) senão, navegador do homelab
# (instagram-gateway, POST /messages com a chave = id do prospect) se configurado, sem bloqueio e dentro de
# browser_openings_per_day; 3) senão abordagem_manual (mensagem pronta para enviar à mão). Navegador pausado ou no
# limite do dia: no ciclo automático a pessoa continua na fila (vai quando o navegador voltar/no dia seguinte), para não
# despejar a fila em "enviar à mão" e arriscar mensagem dupla; pelo botão "Enviar agora" vira abordagem_manual.
#
# Revisão do PR #84 (10/12/2026): antes de qualquer envio (ciclo, OpenJob, "Enviar agora", follow-up) a conta não pode
# estar em exclude_usernames, e antes de escolher o canal a conversa não pode ter a etiqueta ia-desativada (conferido
# de novo quando o OpenJob executa e na conferência de um envio incerto). Pelo navegador, a reserva (approached_at) e o
# estado recuperável verificando_envio são gravados JUNTOS, numa só atualização, antes do POST /messages: se o worker
# cair durante o pedido, o próximo passo repete a mesma chave e o gateway devolve o resultado original.
#
# Conversa existente (10/12/2026): quem já tem conversa no Direct (lista do navegador) ou mensagens na Evo nunca recebe
# abertura nem gasta triagem: vira conversa_existente (SocialSelling::ExistingConversation), conferido no passo, antes de
# cada triagem e em open! (ciclo, OpenJob, "Enviar agora"). O navegador só abre conversa nova depois de uma leitura
# completa recente das conversas do Direct (SocialSelling::DirectSync.fresh?).
# Triagem: percorre os pendentes em ordem até TRIAGES_PER_STEP triagens de fato; quem espera a vez do navegador (1
# leitura de perfil por minuto) é pulado e a busca segue para os próximos (business_discovery não depende do navegador).
class SocialSelling::Cycle
  TRIAGES_PER_STEP = 3
  TRIAGE_SCAN_MAX = 300 # pendentes olhados por passo à procura de quem não depende do navegador
  ERRORS_TO_PAUSE = 3
  OUTCOME_IDLE = 1.hour
  BROWSER_LEASE = SocialSelling::Gateway::MESSAGE_TIMEOUT + 60
  FOLLOWUP_TRIES = 3 # tentativas de gerar o texto de cada follow-up antes de desistir dele
  BROWSER_HISTORY_LIMIT = 30 # mensagens do Direct lidas antes de um follow-up pelo navegador

  attr_reader :setting
  attr_accessor :lease_held # true quando quem chama segura o lease da caixa (passo do ciclo ou OpenJob)

  def initialize(setting)
    @setting = setting
  end

  def step(force: false)
    return result('desligado', 'Social Selling desligado nesta caixa') unless setting.enabled? || force
    return result('pausado', setting.paused_reason) if setting.paused_reason.present?
    return result('ocupado', 'outro passo em andamento') unless setting.acquire_lease!

    self.lease_held = true
    begin
      skip_excluded
      sync_all
      triaged = triage_pending
      outcome = send_next
      outcome ||= if triaged.positive? then result('triagem', "#{triaged} perfil(is) triado(s)")
                  elsif @triage_deferred.to_i.positive?
                    result('aguardando_navegador', "#{@triage_deferred} perfil(is) aguardando a vez do navegador para a triagem")
                  else result('nada_a_fazer', 'fila vazia')
                  end
      outcome
    ensure
      setting.release_lease!
    end
  end

  # ---------- ações individuais (também usadas pela tela) ----------
  def triage!(prospect)
    dossier = SocialSelling::Triage.new(setting).call(prospect)
    ok, reason = SocialSelling::Decision.call(dossier, force: prospect.force_approach)
    prospect.dossier = dossier
    prospect.decision = ok ? 'abordar' : 'nao_abordar'
    prospect.decision_reason = reason.to_s.first(250)
    prospect.status = ok ? 'triado' : 'nao_abordar'
    prospect.error_code = nil
    SocialSelling::OpeningWriter.new(setting).assign(prospect) if ok && !SocialSelling::OpeningWriter.current?(prospect)
    prospect.add_event('perfil_navegador', 'Perfil lido pelo navegador') if dossier['fonte'].to_s.start_with?('navegador')
    prospect.add_event('triagem', ok ? "Abordar: #{reason}" : "Não abordar: #{reason}")
    if ok
      prospect.clear_lost
      SocialSelling::Pipeline.reopen(setting, prospect)
    else
      prospect.mark_lost("Fora do perfil: #{reason}")
      SocialSelling::Pipeline.lose(setting, prospect, "fora do perfil: #{reason}")
    end
    prospect.save!
    ok
  rescue SocialSelling::Triage::Deferred => e
    # sem vez no navegador agora: continua como está e tenta de novo (nunca vira "sem dados")
    if prospect.dossier.blank? || prospect.dossier['pendente_navegador']
      prospect.dossier = { 'pendente_navegador' => true, 'erro_graph' => e.graph_error, 'adiado_por' => e.message,
                           'adiado_em' => Time.current.iso8601 }
      prospect.save!
    end
    nil
  rescue SocialSelling::Llm::Error => e
    prospect.update!(status: 'erro', error_code: e.message.first(60))
    prospect.add_event!('erro', "Triagem falhou (#{e.message})")
    false
  end

  # Abertura de um prospect (ciclo ou "Enviar agora"). API com janela -> navegador -> envio manual.
  # browser_async: o botão da tela não espera os ~2 min do navegador (SocialSelling::OpenJob faz o envio).
  def open!(prospect, manual: false, browser_async: false)
    return result('ja_abordado', prospect.username, prospect) if prospect.approached_at.present?
    return exclude!(prospect) if excluded?(prospect)

    sender = SocialSelling::Sender.new(setting)
    sender.link(prospect)
    return ai_disabled!(prospect) if sender.ai_disabled?(prospect)
    if (src = SocialSelling::ExistingConversation.source(setting, prospect))
      SocialSelling::ExistingConversation.mark!(setting, prospect, src, sender: sender)
      return result(SocialSelling::ExistingConversation::STATUS, prospect.username, prospect)
    end

    # abertura das regras atuais (refeita se for de versão antiga); sem modelo, nada sai e a pessoa volta ao fim da fila
    unless SocialSelling::OpeningWriter.current?(prospect)
      SocialSelling::OpeningWriter.new(setting).assign(prospect)
      prospect.save! if prospect.opening_message.present? # a reserva recarrega o prospect antes do envio
    end
    return hold_without_text(prospect) if prospect.opening_message.blank?
    return open_by_api(prospect, sender, manual) if prospect.contact && prospect.window_open?

    route, reason = browser_route
    if route == :ok
      return schedule_browser_open(prospect) if browser_async

      return open_by_browser(prospect, manual)
    end
    if route == :wait && !manual
      prospect.save! if prospect.changed?
      return result('aguardando_navegador', reason, prospect)
    end

    if route == :none
      reason = prospect.contact ? 'janela de 24 h fechada' : 'a pessoa ainda não escreveu para a conta'
    end
    prospect.status = 'abordagem_manual'
    prospect.add_event('manual', "Enviar à mão: #{reason}#{' (a API da Meta só envia a quem escreveu nas últimas 24 h)' if route == :none}")
    prospect.save!
    result('abordagem_manual', reason, prospect)
  end

  # Envio pelo navegador (ciclo, OpenJob ou nova tentativa de verificando_envio). A chave de idempotência é o id do
  # prospect: o gateway nunca manda duas vezes, mesmo que a Evo repita o pedido depois de um timeout.
  # repeat: conferência de um pedido anterior (verificando_envio); sem repeat, a reserva acabou de ser gravada.
  def deliver_by_browser(prospect, manual: false, repeat: false)
    setting.extend_lease!(BROWSER_LEASE) if lease_held
    res = SocialSelling::Gateway.new(setting).send_message(username: prospect.username, text: prospect.opening_message,
                                                           idempotency_key: prospect.id)
    browser_sent(prospect, res, manual)
  rescue SocialSelling::Gateway::Blocked => e
    release_opening(prospect, 'navegador_bloqueado', "Navegador bloqueado (#{SocialSelling::Browser.motivo_text(e.motivo)}): nada saiu")
    SocialSelling::Browser.block!(setting, e.motivo)
    result('navegador_bloqueado', e.motivo, prospect)
  rescue SocialSelling::Gateway::Busy, SocialSelling::Gateway::Unavailable => e
    # em verificação, o envio original pode estar em curso ou já ter saído: continua verificando com a mesma chave
    repeat ? prospect.touch : release_opening(prospect)
    busy = e.is_a?(SocialSelling::Gateway::Busy)
    result(busy ? 'navegador_ocupado' : 'navegador_indisponivel',
           busy ? 'o navegador está fazendo outra ação; tenta no próximo passo' : e.code, prospect)
  rescue SocialSelling::Gateway::Uncertain => e
    # o pedido pode ter chegado: a mesma chave é repetida nos próximos passos até o gateway dizer o que houve
    first = !repeat
    prospect.status = 'verificando_envio'
    prospect.opening_channel = 'navegador'
    prospect.error_code = e.code.first(60)
    prospect.add_event('verificando_envio', 'O navegador não respondeu a tempo; conferindo o envio com a mesma chave') if first
    prospect.save!
    prospect.touch
    result('verificando_envio', e.code, prospect)
  rescue SocialSelling::Gateway::KeyReused
    # o gateway já tem um envio com esta chave (o texto mudou depois): conta como enviado e pede conferência,
    # nunca desfaz a reserva (outro caminho, como a API, mandaria a abertura de novo)
    browser_sent(prospect, { 'status' => 'incerto', 'motivo' => 'chave_ja_usada' }, manual)
  rescue SocialSelling::Gateway::Error => e
    release_opening(prospect, 'erro', "Abertura pelo navegador falhou (#{e.code}): nada saiu", error: "navegador_#{e.code}")
    browser_error!(e.code)
    result('abertura', "Abertura: navegador_#{e.code} para @#{prospect.username}", prospect)
  end

  # Follow-up escrito pelo modelo com o histórico da conversa (SocialSelling::FollowupWriter). Quem respondeu não recebe
  # follow-up (o agente conduz); sem texto válido nada sai e a tentativa é contada (FOLLOWUP_TRIES por número).
  def followup!(prospect, number)
    return result('respondeu', prospect.username, prospect) if replied?(prospect)

    text = SocialSelling::FollowupWriter.new(setting).call(prospect, number)
    return followup_without_text(prospect, number) if text.blank?

    res = SocialSelling::Sender.new(setting).deliver(prospect, text)
    prospect.followups_sent += 1 if res.ok
    register_send(prospect, 'followups', res, "Follow-up #{number}")
  end

  # ---------- passo ----------
  private

  def result(action, detail = nil, prospect = nil)
    data = { 'action' => action, 'detail' => detail, 'prospect_id' => prospect&.id, 'at' => Time.current.iso8601 }.compact
    setting.update_columns(last_run_at: Time.current, last_run_result: data) unless %w[ocupado].include?(action)
    data
  end

  def prospects
    SocialSellingProspect.where(inbox_id: setting.inbox_id)
  end

  def sync_all
    sender = SocialSelling::Sender.new(setting)
    prospects.where(status: %w[abordado respondeu abordagem_manual sem_janela triado erro conversa_existente ia_desativada]).find_each do |p|
      sync(p, sender)
    rescue StandardError => e
      Rails.logger.error("[SocialSelling] sync prospect=#{p.id.to_s.first(8)} #{e.class.name}")
    end
  end

  def sync(prospect, sender)
    before_in = prospect.last_incoming_at
    sender.link(prospect)
    check_delivery(prospect)
    conv = prospect.conversation
    if conv&.label_list&.include?(SocialSelling::Sender::LABEL) && prospect.status != 'ia_desativada' && SocialSellingProspect::ACTIVE.include?(prospect.status)
      prospect.status = 'ia_desativada'
      prospect.add_event('ia_desativada', 'Conversa com a etiqueta ia-desativada: nenhum envio automático')
    elsif prospect.status == 'ia_desativada' && prospect.contact && !sender.ai_disabled?(prospect)
      reactivate(prospect)
    end
    return if SocialSelling::ExistingConversation.check!(setting, prospect, sender: sender)

    replied = prospect.last_incoming_at.present? && prospect.last_outgoing_at.present? && prospect.last_incoming_at > prospect.last_outgoing_at
    if replied && %w[abordado abordagem_manual sem_janela].include?(prospect.status) && prospect.approached_at.present?
      prospect.status = 'respondeu'
      prospect.add_event('respondeu', 'A pessoa respondeu; o agente de IA continua a conversa')
      SocialSelling::Pipeline.move(setting, prospect, 'qualificacao')
    elsif prospect.status == 'abordagem_manual' && prospect.last_incoming_at != before_in && prospect.approached_at.nil? && prospect.window_open?
      prospect.status = 'triado' # escreveu para a conta: agora dá para enviar pela API
      prospect.add_event('janela', 'A pessoa escreveu para a conta: abertura liberada pela API')
    end
    check_outcome(prospect) if prospect.status == 'respondeu'
    prospect.save! if prospect.changed?
  end

  # A etiqueta ia-desativada saiu da conversa (alguém religou a IA): volta à situação de antes.
  def reactivate(prospect)
    replied = prospect.last_incoming_at.present? && prospect.last_outgoing_at.present? && prospect.last_incoming_at > prospect.last_outgoing_at
    prospect.status = if prospect.approached_at.nil? then 'triado'
                      elsif replied then 'respondeu'
                      else 'abordado'
                      end
    prospect.add_event('ia_reativada', 'A IA foi religada nesta conversa')
  end

  # Mensagem nossa recusada pela Meta (status failed) -> erro visível; 3 seguidos pausam o ciclo.
  def check_delivery(prospect)
    return if prospect.last_message_id.blank?

    msg = Message.find_by(id: prospect.last_message_id)
    return unless msg&.failed?

    code = (msg.content_attributes || {})['external_error'].to_s[/\d{2,}/]
    prospect.status = 'erro'
    prospect.error_code = code ? "meta_#{code}" : 'meta_failed'
    prospect.last_message_id = nil
    prospect.add_event('erro', "A Meta recusou a mensagem (#{prospect.error_code})")
    errors = setting.bump!('openings', false)['consecutive_errors']
    pause!("#{ERRORS_TO_PAUSE} envios recusados seguidos (último: #{prospect.error_code})") if errors >= ERRORS_TO_PAUSE
  end

  def check_outcome(prospect)
    last = [prospect.last_incoming_at, prospect.conversation&.last_activity_at].compact.max
    return if last.nil? || Time.current - last < OUTCOME_IDLE
    return if prospect.outcome_checked_at.present? && prospect.outcome_checked_at > last

    prospect.outcome_checked_at = Time.current
    out = SocialSelling::Outcome.new(setting).call(prospect.conversation)
    return unless %w[ganho perdido].include?(out)

    prospect.status = out
    prospect.outcome = out
    prospect.add_event(out, out == 'ganho' ? 'Passou o contato / aceitou falar com o time' : 'Conversa encerrada sem interesse')
    prospect.mark_lost('Conversa encerrada sem interesse') if out == 'perdido'
    SocialSelling::Pipeline.move(setting, prospect, out)
  end

  # Até TRIAGES_PER_STEP triagens. Quem espera a vez do navegador (1 leitura de perfil por minuto) não conta e a busca
  # segue para os próximos pendentes (até TRIAGE_SCAN_MAX), que podem ser triados pela Graph API. Quem já tem conversa
  # sai da fila sem gastar triagem.
  def triage_pending
    n = 0
    @triage_deferred = 0
    sender = SocialSelling::Sender.new(setting)
    prospects.where(status: 'pendente_triagem').order(:created_at).limit(TRIAGE_SCAN_MAX).each do |p|
      break if n >= TRIAGES_PER_STEP
      next if SocialSelling::ExistingConversation.check!(setting, p, sender: sender)

      res = triage!(p)
      res.nil? ? @triage_deferred += 1 : n += 1
    end
    n
  end

  def send_next
    unless setting.in_business_hours?
      return result('fora_do_horario',
                    "Envios só entre #{setting[:hours_start]}h e #{setting[:hours_end]}h (Brasília)")
    end
    if setting.next_send_at&.future?
      return result('aguardando_intervalo',
                    "Próximo envio às #{setting.next_send_at.in_time_zone(setting.zone).strftime('%H:%M')}")
    end

    verify_browser_send || followup_due || opening_due
  end

  # Abertura pelo navegador sem resposta (timeout): repete a mesma chave; o gateway devolve o resultado original.
  # Navegador ocupado ou homelab fora: a conferência fica para o próximo passo e o passo segue (follow-ups e aberturas
  # pela API não esperam o homelab).
  def verify_browser_send
    prospect = prospects.where(status: 'verificando_envio').order(:updated_at).first
    return unless prospect && SocialSelling::Browser.usable?(setting)

    sender = SocialSelling::Sender.new(setting)
    sender.link(prospect)
    stop = if excluded?(prospect) then 'excluido'
           elsif sender.ai_disabled?(prospect) then 'ia_desativada'
           end
    return hold_verification(prospect, stop) if stop

    res = deliver_by_browser(prospect, repeat: true)
    res unless %w[navegador_ocupado navegador_indisponivel].include?(res['action'])
  end

  def followup_due
    return if setting.counters['followups'].to_i >= setting[:max_followups_per_day].to_i

    excluded = setting.excluded_usernames.to_set
    route, = browser_followup_route
    prospects.where(status: 'abordado').where.not(last_outgoing_at: nil).order(:last_outgoing_at).each do |p|
      next if excluded.include?(p.username) # lista de exclusão vale para qualquer envio
      next if replied?(p) # respondeu e o sync ainda não marcou: o agente conduz
      next if followup_failures(p, p.followups_sent + 1) >= FOLLOWUP_TRIES

      due = setting.business_time(p.last_outgoing_at + setting[:followup_after_hours].to_f.hours)
      next if Time.current < due

      # o último follow-up também ganha o prazo para a pessoa responder antes de virar perdido
      if p.followups_sent >= setting[:max_followups].to_i
        p.status = 'perdido'
        p.outcome = 'perdido'
        p.add_event('perdido', "Sem resposta depois de #{p.followups_sent} follow-up(s)")
        p.mark_lost("Sem resposta depois de #{p.followups_sent} follow-up(s)")
        SocialSelling::Pipeline.move(setting, p, 'perdido')
        p.save!
        next
      end

      # API oficial quando a pessoa escreveu nas últimas 24 h; senão o navegador do homelab (11/12/2026: aberturas pelo
      # navegador vão a quem nunca escreveu, então só ele alcança essas pessoas). Navegador sem vez agora: espera.
      return followup!(p, p.followups_sent + 1) if p.conversation_id && p.window_open?
      return followup_by_browser!(p, p.followups_sent + 1) if route == :ok
      next if route == :wait

      p.status = 'sem_janela'
      p.add_event('sem_janela', 'Follow-up não enviado: a janela de 24 h da Meta fechou')
      p.save!
    end
    nil
  end

  # Navegador para follow-up: configurado, no horário, sem pausa e com vez no limite diário de follow-ups.
  # Não depende da leitura do Direct (só vale para quem já foi abordado, então nunca abre conversa nova).
  def browser_followup_route
    return [:none, nil] unless SocialSelling::Gateway.configured?(setting)
    return [:wait, 'fora do horário'] unless setting.in_business_hours?
    return [:wait, 'navegador pausado'] if setting.browser_paused?

    [:ok, nil]
  end

  # Follow-up pelo navegador do homelab (11/12/2026, Ricardo). Antes de escrever, lê a conversa no Direct: se a pessoa
  # respondeu (a resposta pode não ter chegado à Evo ligada ao prospect), nada sai e ela passa a "respondeu"; o histórico
  # lido é o contexto do FollowupWriter. Chave de idempotência por número e tentativa: o gateway nunca manda duas vezes.
  def followup_by_browser!(prospect, number)
    setting.extend_lease!(BROWSER_LEASE * 2) if lease_held
    gateway = SocialSelling::Gateway.new(setting)
    data = gateway.thread(prospect.username, limit: BROWSER_HISTORY_LIMIT)
    msgs = Array(data['messages']).select { |m| %w[entrada saida].include?(m['direction']) }
    return followup_failed(prospect, number, 'sem_historico', 'a conversa no Direct não tem mensagens nossas') if
      msgs.none? { |m| m['direction'] == 'saida' }
    return browser_replied!(prospect, msgs.last) if msgs.last['direction'] == 'entrada'

    text = SocialSelling::FollowupWriter.new(setting).call(prospect, number, history: self.class.direct_history_text(msgs))
    return followup_without_text(prospect, number) if text.blank?

    setting.extend_lease!(BROWSER_LEASE) if lease_held
    key = "#{prospect.id}:followup#{number}:#{followup_failures(prospect, number)}"
    res = gateway.send_message(username: prospect.username, text: text, idempotency_key: key)
    if %w[enviado incerto].include?(res['status'])
      browser_followup_sent(prospect, number, res, uncertain: res['status'] == 'incerto')
    else
      followup_failed(prospect, number, "navegador_#{res['motivo'].presence || 'nao_enviado'}", 'nada saiu', browser: true)
    end
  rescue SocialSelling::Gateway::Blocked => e
    SocialSelling::Browser.block!(setting, e.motivo)
    result('navegador_bloqueado', e.motivo, prospect)
  rescue SocialSelling::Gateway::Busy, SocialSelling::Gateway::Unavailable => e
    result(e.is_a?(SocialSelling::Gateway::Busy) ? 'navegador_ocupado' : 'navegador_indisponivel', e.code, prospect)
  rescue SocialSelling::Gateway::NotFound
    followup_failed(prospect, number, 'conversa_nao_encontrada', 'a conversa não foi achada no Direct')
  rescue SocialSelling::Gateway::Uncertain, SocialSelling::Gateway::KeyReused => e
    # o pedido pode ter chegado: conta como enviado (nunca arriscar a mensagem dupla) e pede conferência
    browser_followup_sent(prospect, number, { 'motivo' => e.code }, uncertain: true)
  rescue SocialSelling::Gateway::Error => e
    followup_failed(prospect, number, "navegador_#{e.code}", 'nada saiu', browser: true)
  end

  def self.direct_history_text(msgs)
    msgs.last(BROWSER_HISTORY_LIMIT).map do |m|
      at = Time.zone.parse(m['sent_at'].to_s)&.in_time_zone('America/Sao_Paulo')&.strftime('%d/%m %H:%M')
      "[#{at}] #{m['direction'] == 'entrada' ? 'Pessoa' : 'Incon'}: #{m['text'].to_s.squish.first(400)}"
    end.join("\n")
  end

  def opening_due
    return unless setting[:auto_approach]
    return result('limite_diario_aberturas', "Limite de #{setting[:max_openings_per_day]} aberturas por dia atingido") if
      setting.counters['openings'].to_i >= setting[:max_openings_per_day].to_i

    queue = prospects.where(status: 'triado', approached_at: nil).order(:updated_at)
    route, reason = browser_route
    if route == :wait
      # navegador sem vez agora: só quem tem janela aberta sai (pela API); o resto espera na fila
      prospect = queue.where('last_incoming_at > ?', SocialSellingProspect::WINDOW.ago + SocialSellingProspect::WINDOW_MARGIN).first
      return result('aguardando_navegador', reason) if prospect.nil? && queue.exists?
    else
      prospect = queue.first
    end
    open!(prospect) if prospect
  end

  # :ok = usar o navegador; :wait = configurado mas sem vez agora (fora do horário, pausado, limite do dia);
  # :none = não configurado. O navegador nunca envia fora do horário comercial, nem pelo "Enviar agora" da tela.
  def browser_route
    return [:none, nil] unless SocialSelling::Gateway.configured?(setting)
    unless setting.in_business_hours?
      return [:wait, "o navegador só envia entre #{setting[:hours_start]}h e #{setting[:hours_end]}h (Brasília)"]
    end
    return [:wait, "navegador pausado: #{SocialSelling::Browser.motivo_text(setting.state_for('browser')['motivo'])}"] if setting.browser_paused?
    return [:wait, "limite de #{setting[:browser_openings_per_day]} aberturas pelo navegador hoje"] if setting.browser_openings_left <= 0
    return [:wait, 'aguardando a leitura das conversas do Direct (quem já conversa não recebe abertura)'] unless SocialSelling::DirectSync.fresh?(setting)

    [:ok, nil]
  end

  def open_by_api(prospect, sender, manual)
    # reserva ANTES de enviar: se algo cair no meio, nunca haverá segunda abertura
    return result('ja_abordado', prospect.username, prospect) unless reserve(prospect)

    prospect.reload
    sender.link(prospect)
    res = sender.deliver(prospect, prospect.opening_message)
    register_send(prospect, 'openings', res, 'Abertura', manual: manual)
  end

  def open_by_browser(prospect, manual)
    prospect.save! if prospect.changed?
    return result('ja_abordado', prospect.username, prospect) unless reserve_for_browser(prospect)

    prospect.reload
    deliver_by_browser(prospect, manual: manual)
  end

  # Reserva + estado recuperável numa só atualização, ANTES do POST /messages (ver o cabeçalho).
  def reserve_for_browser(prospect)
    reserve(prospect, status: 'verificando_envio', opening_channel: 'navegador', error_code: nil)
  end

  def excluded?(prospect)
    setting.excluded_usernames.include?(SocialSellingProspect.normalize(prospect.username))
  end

  def exclude!(prospect)
    prospect.status = 'pulado'
    prospect.add_event('excluido', 'Conta na lista de exclusão: nunca abordar')
    prospect.save!
    result('excluido', prospect.username, prospect)
  end

  def ai_disabled!(prospect)
    prospect.status = 'ia_desativada'
    prospect.add_event('ia_desativada', 'Conversa com a etiqueta ia-desativada: nenhuma abertura automática')
    prospect.save!
    result('ia_desativada', prospect.username, prospect)
  end

  # Quem entrou na lista de exclusão ainda na fila sai dela (inclusive quem esperava o OpenJob).
  def skip_excluded
    names = setting.excluded_usernames
    return if names.empty?

    prospects.where(username: names, approached_at: nil, status: SocialSellingProspect::QUEUE + %w[abordagem_manual sem_janela erro])
             .find_each { |p| exclude!(p) }
  end

  # Conferência de um envio pelo navegador interrompida por exclusão/etiqueta: o pedido NÃO é repetido (poderia ser o
  # primeiro a chegar ao gateway); a reserva fica e o envio fica para conferir no Instagram.
  def hold_verification(prospect, stop)
    prospect.status = stop == 'excluido' ? 'pulado' : 'ia_desativada'
    prospect.opening_uncertain = true
    why = stop == 'excluido' ? 'a conta entrou na lista de exclusão' : 'a conversa ganhou a etiqueta ia-desativada'
    prospect.add_event(stop, "Conferência do envio pelo navegador interrompida: #{why}. Conferir no Instagram se a abertura saiu")
    prospect.save!
    result(stop, prospect.username, prospect)
  end

  def schedule_browser_open(prospect)
    prospect.add_event('agendado', 'Abertura pelo navegador pedida pela tela; envio em segundo plano')
    prospect.save!
    SocialSelling::OpenJob.perform_later(prospect.id)
    result('abertura_agendada', "Abertura pelo navegador agendada para @#{prospect.username}", prospect)
  end

  def reserve(prospect, **attributes)
    setting.with_lock do
      next false if SocialSelling::ExistingConversation.diagnostic_invitation?(setting, prospect, include_in_flight: true)

      now = Time.current
      SocialSellingProspect.where(id: prospect.id, approached_at: nil)
                           .update_all(approached_at: now, updated_at: now, **attributes) == 1
    end
  end

  # Nada saiu: desfaz a reserva para a abertura poder ser tentada de novo.
  def release_opening(prospect, event = nil, text = nil, error: nil)
    prospect.approached_at = nil
    prospect.status = error ? 'erro' : 'triado'
    prospect.error_code = error&.first(60)
    prospect.opening_channel = nil
    prospect.add_event(event, text) if event
    prospect.save!
  end

  def browser_sent(prospect, res, manual)
    case res['status']
    when 'enviado', 'incerto'
      uncertain = res['status'] == 'incerto'
      setting.bump!('browser_openings', true)
      setting.bump!('openings', true)
      prospect.assign_attributes(status: 'abordado', opening_channel: 'navegador', opening_uncertain: uncertain, error_code: nil,
                                 browser_thread_id: res['thread_id'].presence, last_outgoing_at: Time.current)
      prospect.approached_at ||= Time.current
      prospect.add_event('abertura_navegador', "Abertura enviada pelo navegador#{' (manual pela tela)' if manual}")
      prospect.add_event('envio_incerto', "Envio incerto (#{res['motivo'] || 'não confirmado'}): conferir no Instagram") if uncertain
      SocialSelling::Pipeline.move(setting, prospect, 'novo')
      prospect.save!
      setting.update_columns(next_send_at: Time.current + setting.random_interval('opening'))
      result('abertura', "Abertura: #{uncertain ? 'envio incerto' : 'enviada pelo navegador'} para @#{prospect.username}", prospect)
    else
      motivo = res['motivo'].presence || 'nao_enviado'
      release_opening(prospect, 'erro', "Abertura pelo navegador não enviada (#{motivo}): nada saiu", error: "navegador_#{motivo}")
      browser_error!(motivo)
      result('abertura', "Abertura: navegador_#{motivo} para @#{prospect.username}", prospect)
    end
  end

  # Falhas seguidas no navegador pausam SÓ o navegador, e a volta é manual ("Já resolvi, retomar" na tela).
  def browser_error!(code)
    counters = setting.bump!('openings', false)
    return if counters['consecutive_errors'] < ERRORS_TO_PAUSE

    SocialSelling::Browser.block!(setting, 'falhas_seguidas', manual_resume: true, detail: code)
  end

  def register_send(prospect, kind, res, label, manual: false)
    counters = setting.bump!(kind, res.ok)
    if res.ok
      prospect.last_message_id = res.message.id
      prospect.last_outgoing_at = res.message.created_at
      prospect.status = 'abordado'
      prospect.error_code = nil
      prospect.opening_channel = 'api' if kind == 'openings'
      prospect.add_event(kind == 'openings' ? 'abertura' : 'followup', "#{label} enviada#{' (manual pela tela)' if manual}")
      SocialSelling::Pipeline.move(setting, prospect, 'novo') if kind == 'openings'
      setting.update_columns(next_send_at: Time.current + setting.random_interval(kind == 'openings' ? 'opening' : 'followup'))
    else
      prospect.status = res.code == 'ia_desativada' ? 'ia_desativada' : 'erro'
      prospect.error_code = res.code
      prospect.approached_at = nil if kind == 'openings' # nada saiu: a abertura pode ser tentada de novo pela tela
      prospect.add_event('erro', "#{label} não enviada (#{res.code})")
      pause!("#{ERRORS_TO_PAUSE} erros de envio seguidos (último: #{res.code})") if counters['consecutive_errors'] >= ERRORS_TO_PAUSE
    end
    prospect.save!
    result(kind == 'openings' ? 'abertura' : 'followup', "#{label}: #{res.ok ? 'enviada' : res.code} para @#{prospect.username}", prospect)
  end

  def replied?(prospect)
    prospect.last_incoming_at.present? && prospect.last_outgoing_at.present? && prospect.last_incoming_at > prospect.last_outgoing_at
  end

  def hold_without_text(prospect)
    prospect.add_event('sem_mensagem', 'Abertura não gerada (modelo indisponível ou texto fora das regras): nada saiu; tenta de novo depois')
    prospect.save!
    prospect.touch # vai para o fim da fila (ordem por updated_at)
    result('sem_mensagem', prospect.username, prospect)
  end

  def followup_failures(prospect, number)
    (prospect.dossier || {}).dig('followup_falhas', number.to_s).to_i
  end

  # Follow-up pelo navegador saiu (ou pode ter saído): conta como enviado, igual ao follow-up pela API.
  def browser_followup_sent(prospect, number, res, uncertain:)
    setting.bump!('followups', true)
    setting.bump!('browser_followups', true)
    prospect.followups_sent += 1
    prospect.last_outgoing_at = Time.current
    prospect.status = 'abordado'
    prospect.error_code = nil
    prospect.browser_thread_id ||= res['thread_id'].presence
    prospect.add_event('followup', "Follow-up #{number} enviado pelo navegador")
    prospect.add_event('envio_incerto', "Follow-up #{number}: envio incerto (#{res['motivo'] || 'não confirmado'}); conferir no Instagram") if uncertain
    prospect.save!
    setting.update_columns(next_send_at: Time.current + setting.random_interval('followup'))
    result('followup', "Follow-up #{number}: #{uncertain ? 'envio incerto' : 'enviado pelo navegador'} para @#{prospect.username}", prospect)
  end

  # A conversa no Direct termina com mensagem da pessoa: ela respondeu e nada sai (o agente/equipe conduz).
  def browser_replied!(prospect, last)
    at = Time.zone.parse(last['sent_at'].to_s) || Time.current
    prospect.last_incoming_at = [prospect.last_incoming_at, at].compact.max
    prospect.status = 'respondeu'
    prospect.add_event('respondeu', 'A pessoa respondeu no Direct (lido pelo navegador antes do follow-up): nada foi enviado')
    SocialSelling::Pipeline.move(setting, prospect, 'qualificacao')
    prospect.save!
    result('respondeu', prospect.username, prospect)
  end

  # Nada saiu: conta a tentativa deste número (FOLLOWUP_TRIES e desiste) e, se foi o navegador, a falha seguida.
  def followup_failed(prospect, number, code, detail, browser: false)
    fails = (prospect.dossier || {})['followup_falhas'].to_h
    fails[number.to_s] = fails[number.to_s].to_i + 1
    prospect.dossier = (prospect.dossier || {}).merge('followup_falhas' => fails)
    prospect.error_code = code.first(60)
    extra = fails[number.to_s] >= FOLLOWUP_TRIES ? '; desistiu deste follow-up automático (enviar à mão, se fizer sentido)' : ''
    prospect.add_event('erro', "Follow-up #{number} pelo navegador não enviado (#{code}): #{detail}#{extra}")
    prospect.save!
    browser_error!(code) if browser
    result('followup', "Follow-up #{number}: #{code} para @#{prospect.username}", prospect)
  end

  def followup_without_text(prospect, number)
    fails = (prospect.dossier || {})['followup_falhas'].to_h
    fails[number.to_s] = fails[number.to_s].to_i + 1
    prospect.dossier = (prospect.dossier || {}).merge('followup_falhas' => fails)
    extra = fails[number.to_s] >= FOLLOWUP_TRIES ? '; desistiu deste follow-up automático (enviar à mão, se fizer sentido)' : ''
    prospect.add_event('sem_mensagem', "Follow-up #{number} não gerado (modelo indisponível ou texto fora das regras): nada saiu#{extra}")
    prospect.save!
    result('sem_mensagem', "Follow-up #{number}: sem texto para @#{prospect.username}", prospect)
  end

  def pause!(reason)
    setting.update!(paused_reason: reason)
    Rails.logger.warn("[SocialSelling] pausado: #{reason}")
  end
end
