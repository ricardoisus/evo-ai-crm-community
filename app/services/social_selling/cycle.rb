# Ciclo do Social Selling de uma caixa do Instagram (porta do ciclo.py que rodava no Mac, 09/12/2026).
#
# Um passo (job a cada minuto ou botão "Rodar um passo agora"): sincroniza respostas, faz até 3 triagens e no máximo
# UM envio (follow-up vencido primeiro, depois uma abertura). Salvaguardas: horário comercial (08-21 Brasília),
# intervalo aleatório entre envios, limites diários, nunca 2 aberturas à mesma pessoa, janela de 24 h da Meta
# (a API só envia a quem escreveu nas últimas 24 h: sem janela = abordagem manual pela tela), etiqueta ia-desativada
# respeitada, pausa automática após 3 erros de envio seguidos. Tudo fica registrado nos events do prospect e no
# last_run_result da configuração, visíveis na tela.
class SocialSelling::Cycle
  TRIAGES_PER_STEP = 3
  ERRORS_TO_PAUSE = 3
  OUTCOME_IDLE = 1.hour

  attr_reader :setting

  def initialize(setting)
    @setting = setting
  end

  def step(force: false)
    return result('desligado', 'Social Selling desligado nesta caixa') unless setting.enabled? || force
    return result('pausado', setting.paused_reason) if setting.paused_reason.present?
    return result('ocupado', 'outro passo em andamento') unless setting.acquire_lease!

    begin
      sync_all
      triaged = triage_pending
      outcome = send_next
      outcome ||= triaged.positive? ? result('triagem', "#{triaged} perfil(is) triado(s)") : result('nada_a_fazer', 'fila vazia')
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
    prospect.opening_message = SocialSelling::OpeningWriter.new(setting).call(prospect) if ok && prospect.opening_message.blank?
    prospect.add_event('triagem', ok ? "Abordar: #{reason}" : "Não abordar: #{reason}")
    prospect.save!
    ok
  rescue SocialSelling::Llm::Error => e
    prospect.update!(status: 'erro', error_code: e.message.first(60))
    prospect.add_event!('erro', "Triagem falhou (#{e.message})")
    false
  end

  # Abertura de um prospect (ciclo ou "Enviar agora"). Sem conversa/janela -> fila de envio manual.
  def open!(prospect, manual: false)
    return result('ja_abordado', prospect.username, prospect) if prospect.approached_at.present?

    prospect.opening_message = SocialSelling::OpeningWriter.new(setting).call(prospect) if prospect.opening_message.blank?
    sender = SocialSelling::Sender.new(setting)
    sender.link(prospect)
    unless prospect.contact && prospect.window_open?
      reason = prospect.contact ? 'janela de 24 h fechada' : 'a pessoa ainda não escreveu para a conta'
      prospect.status = 'abordagem_manual'
      prospect.add_event('manual', "Enviar à mão: #{reason} (a API da Meta só envia a quem escreveu nas últimas 24 h)")
      prospect.save!
      return result('abordagem_manual', reason, prospect)
    end

    # reserva ANTES de enviar: se algo cair no meio, nunca haverá segunda abertura
    reserved = SocialSellingProspect.where(id: prospect.id, approached_at: nil).update_all(approached_at: Time.current) == 1
    return result('ja_abordado', prospect.username, prospect) unless reserved

    prospect.reload
    sender.link(prospect)
    res = sender.deliver(prospect, prospect.opening_message)
    register_send(prospect, 'openings', res, 'Abertura', manual: manual)
  end

  def followup!(prospect, number)
    text = setting[:followup_messages][number.to_s].to_s
    text = text.gsub('{nome}', prospect.first_name ? ", #{prospect.first_name}" : '')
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
    prospects.where(status: %w[abordado respondeu abordagem_manual sem_janela triado erro]).find_each do |p|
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
    end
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
    SocialSelling::Pipeline.move(setting, prospect, out)
  end

  def triage_pending
    n = 0
    prospects.where(status: 'pendente_triagem').order(:created_at).limit(TRIAGES_PER_STEP).each do |p|
      triage!(p)
      n += 1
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

    followup_due || opening_due
  end

  def followup_due
    return if setting.counters['followups'].to_i >= setting[:max_followups_per_day].to_i

    prospects.where(status: 'abordado').where.not(conversation_id: nil).order(:last_outgoing_at).each do |p|
      if p.followups_sent >= setting[:max_followups].to_i
        p.status = 'perdido'
        p.outcome = 'perdido'
        p.add_event('perdido', "Sem resposta depois de #{p.followups_sent} follow-up(s)")
        SocialSelling::Pipeline.move(setting, p, 'perdido')
        p.save!
        next
      end
      due = setting.business_time(p.last_outgoing_at + setting[:followup_after_hours].to_f.hours)
      next if Time.current < due

      unless p.window_open?
        p.status = 'sem_janela'
        p.add_event('sem_janela', 'Follow-up não enviado: a janela de 24 h da Meta fechou')
        p.save!
        next
      end
      return followup!(p, p.followups_sent + 1)
    end
    nil
  end

  def opening_due
    return unless setting[:auto_approach]
    return result('limite_diario_aberturas', "Limite de #{setting[:max_openings_per_day]} aberturas por dia atingido") if
      setting.counters['openings'].to_i >= setting[:max_openings_per_day].to_i

    prospect = prospects.where(status: 'triado', approached_at: nil).order(:updated_at).first
    open!(prospect) if prospect
  end

  def register_send(prospect, kind, res, label, manual: false)
    counters = setting.bump!(kind, res.ok)
    if res.ok
      prospect.last_message_id = res.message.id
      prospect.last_outgoing_at = res.message.created_at
      prospect.status = 'abordado'
      prospect.error_code = nil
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

  def pause!(reason)
    setting.update!(paused_reason: reason)
    Rails.logger.warn("[SocialSelling] pausado: #{reason}")
  end
end
