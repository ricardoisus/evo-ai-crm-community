# Vigia de falhas do agente de IA numa conversa (Vetorial/Incon, 09/12/2026).
#
# Liga por canal: agent_bot_inboxes.failure_watch = {   (vínculo canal↔agente; alternativa: agent_bots.bot_config['failure_watch'])
#   'enabled' => true,
#   'label' => 'ia-desativada',            # etiqueta posta quando a IA é desativada (padrão)
#   'silence_minutes' => 5,                # tempo sem resposta do agente para agir (padrão 5)
#   'since' => '2026-12-09T21:00:00Z',     # opcional: ignora mensagens anteriores (ligar sem mexer no passado)
#   'notify_user_ids' => ['<uuid>'],       # usuários avisados no sino/push do Evo
#   'pipeline_id' => '<uuid>', 'pipeline_stage_id' => '<uuid>',  # opcional: garante o card no pipeline
#   'disqualified_pipeline_stage_id' => '<uuid>'                   # opcional: etapa do desqualificado (ex.: Perdido)
# }
#
# A configuração mora no vínculo porque o evo-ai-core-service reescreve agent_bots.bot_config inteiro a cada edição do
# agente (modelo, prompt) e apagava a chave failure_watch (aconteceu em 09/12/2026). Grave pelo
# POST /inboxes/:id/set_agent_bot com agent_bot_config.failure_watch.
#
# O agente também se desativa sozinho (lead totalmente desqualificado) pela ferramenta HTTP desativar_ia ->
# POST /public/api/v1/agent_bots/disable_ai (Public::Api::V1::AgentBotActionsController) -> #disable_by_agent!.
#
# Detecta:
#   mudo  = a última mensagem pública é do contato e ficou sem resposta >= silence_minutes (até 23 h);
#   falha = mensagem nossa (agente, API ou humano) com status failed nas últimas 2 h (Meta recusou), com o código.
# Reage UMA vez, como um humano faria:
#   mudo  = entrega de novo ao agente, pelo mesmo caminho do listener (áudio passa pela transcrição do canal);
#   falha = reenvia a mesma mensagem (mesmo caminho do POST .../messages/:id/retry).
# Se, passados silence_minutes, continuou sem resposta / recusado de novo:
#   etiqueta (o vínculo canal↔agente passa a ignorá-la), nota privada com motivo e código, aviso no Evo,
#   card garantido no pipeline. Nenhuma nova tentativa automática enquanto a etiqueta existir.
# Reativar = remover a etiqueta da conversa no painel.
#
# Idempotente: o estado de cada evento fica em conversations.additional_attributes['failure_watch'];
# a desativação (e o aviso) acontece uma vez por evento. Log sem conteúdo nem dados do contato.
class AgentBots::FailureWatchService
  DEFAULT_LABEL = 'ia-desativada'.freeze
  MAX_SILENCE = 23.hours
  FAILURE_WINDOW = 2.hours
  KEEP_EVENTS = 20
  REASONS = {
    'mudo' => 'o agente não respondeu à mensagem do contato',
    'falha' => 'o envio da nossa mensagem foi recusado',
    'desqualificado' => 'o agente classificou o lead como totalmente desqualificado'
  }.freeze

  attr_reader :conversation, :agent_bot, :config, :now

  def initialize(conversation:, agent_bot:, now: Time.current)
    @conversation = conversation
    @agent_bot = agent_bot
    @now = now
    @config = self.class.config_for(agent_bot: agent_bot, agent_bot_inbox: agent_bot_inbox)
  end

  # Vínculo canal↔agente primeiro (não é tocado pelo core); bot_config só como alternativa antiga.
  def self.config_for(agent_bot:, agent_bot_inbox:)
    from_inbox = agent_bot_inbox.respond_to?(:failure_watch) ? agent_bot_inbox.failure_watch : nil
    return from_inbox.to_h.stringify_keys if from_inbox.present?

    ((agent_bot&.bot_config || {})['failure_watch'] || {}).to_h.stringify_keys
  end

  def self.enabled?(config)
    ActiveModel::Type::Boolean.new.cast(config['enabled']) == true
  end

  def label_title
    config['label'].presence || DEFAULT_LABEL
  end

  def silence
    (config['silence_minutes'].presence || 5).to_i.minutes
  end

  # Chamado pelo próprio agente (ferramenta desativar_ia): lead totalmente desqualificado não é atendido.
  # Idempotente por conversa. Retorna 'desativado' ou 'ja_desativada'.
  def disable_by_agent!(reason)
    return 'ja_desativada' if conversation.label_list.include?(label_title)

    close_open_events('ignorado') # o agente assumiu a decisão; nenhuma tentativa pendente continua
    key = "desqualificado:#{now.to_i}"
    code = reason.to_s.squish.first(140).presence || 'sem_motivo'
    events[key] = { 'type' => 'desqualificado', 'phase' => 'tentado', 'code' => code, 'at' => now.iso8601, 'tried_at' => now.iso8601 }
    disable(key, code, stage_id: config['disqualified_pipeline_stage_id'])
  end

  # Retorna a ação tomada (string) ou nil.
  def perform
    return if conversation.label_list.include?(label_title) && close_open_events('ignorado')
    return if conversation.label_list.include?(label_title)
    return unless %w[open pending].include?(conversation.status.to_s)
    return if conversation.contact&.blocked?

    judged = judge_open_event
    return judged if judged
    return if open_event

    detect_and_try
  end

  private

  # ---------- estado ----------
  def state
    @state ||= (conversation.additional_attributes || {})['failure_watch'] || { 'events' => {} }
  end

  def events
    state['events'] ||= {}
  end

  def save_state!
    events.keys.sort_by { |k| events[k]['at'].to_s }.first([events.size - KEEP_EVENTS, 0].max).each { |k| events.delete(k) }
    attrs = (conversation.additional_attributes || {}).merge('failure_watch' => state)
    conversation.update_column(:additional_attributes, attrs) # sem callbacks: não é atividade da conversa
  end

  def open_event
    events.find { |_k, e| e['phase'] == 'tentado' }
  end

  def close_open_events(phase)
    closed = false
    events.each_value do |e|
      next unless e['phase'] == 'tentado'

      e['phase'] = phase
      e['closed_at'] = now.iso8601
      closed = true
    end
    save_state! if closed
    closed
  end

  # ---------- mensagens ----------
  def public_messages
    @public_messages ||= conversation.messages.where(private: false, message_type: %i[incoming outgoing])
                                     .reorder(:created_at).to_a
  end

  def since
    config['since'].present? ? Time.zone.parse(config['since'].to_s) : nil
  rescue ArgumentError
    nil
  end

  def error_code(message)
    raw = (message.content_attributes || {})['external_error'].to_s
    digits = raw[/\d{2,}/]
    digits ? "meta_#{digits}" : 'meta_failed'
  end

  # ---------- julgar a tentativa anterior ----------
  def judge_open_event
    key, ev = open_event
    return unless key
    return if now - Time.zone.parse(ev['tried_at']) < silence - 1.minute

    message = public_messages.find { |m| m.id.to_s == ev['message_id'] }
    if ev['type'] == 'mudo'
      t0 = message&.created_at || Time.zone.parse(ev['at'])
      replies = public_messages.select { |m| m.outgoing? && m.created_at > t0 }
      return resolve(key) if replies.any? { |m| !m.failed? }

      disable(key, replies.any? ? error_code(replies.last) : 'agente_sem_resposta')
    else
      return resolve(key) unless message&.reload&.failed?

      disable(key, error_code(message))
    end
  end

  def resolve(key)
    events[key]['phase'] = 'resolvido'
    events[key]['closed_at'] = now.iso8601
    save_state!
    log("resolvido #{events[key]['type']}")
    'resolvido'
  end

  # ---------- detectar e tentar uma vez ----------
  def detect_and_try
    failed = public_messages.select do |m|
      m.outgoing? && m.failed? && m.created_at >= now - FAILURE_WINDOW && after_since?(m) && !events.key?("falha:#{m.id}")
    end
    return try_resend(failed.last) if failed.any?

    last = public_messages.last
    return unless last&.incoming? && after_since?(last) && !events.key?("mudo:#{last.id}")
    return unless last.created_at <= now - silence && last.created_at >= now - MAX_SILENCE
    return unless agent_bot_inbox&.should_process_conversation?(conversation)

    try_redispatch(last)
  end

  def after_since?(message)
    since.nil? || message.created_at >= since
  end

  def start_event(type, message, code)
    key = "#{type}:#{message.id}"
    events[key] = { 'type' => type, 'message_id' => message.id.to_s, 'phase' => 'tentado', 'code' => code,
                    'at' => message.created_at.iso8601, 'tried_at' => now.iso8601 }
    save_state! # grava ANTES de agir: se cair no meio, nunca há segunda tentativa
    log("detectado #{type} cod=#{code}; tentativa unica")
    key
  end

  def try_resend(message)
    code = error_code(message)
    key = start_event('falha', message, code)
    attrs = (message.content_attributes || {}).except('external_error')
    message.update!(status: :sent, content_attributes: attrs)
    ::SendReplyJob.perform_now(message.id)
    message.reload
    return disable(key, error_code(message)) if message.failed?

    'tentado_falha'
  rescue StandardError => e
    disable(key, "reenvio_#{e.class.name.demodulize.underscore}") if key
  end

  def try_redispatch(last)
    key = start_event('mudo', last, 'sem_resposta')
    last_out = public_messages.select(&:outgoing?).map(&:created_at).max
    pending = public_messages.select { |m| m.incoming? && (last_out.nil? || m.created_at > last_out) }

    if pending.last.attachments.any? { |a| a.file_type.to_s == 'audio' } && agent_bot_inbox&.audio_transcription_active?
      AgentBots::TranscribeAudioAndDispatchJob.perform_later(agent_bot.id, pending.last.id, 'message_created')
      return 'tentado_mudo'
    end

    content = pending.map { |m| m.content.to_s.strip }.compact_blank.join("\n")
    return disable(key, 'mensagem_vazia') if content.blank?

    payload = pending.last.webhook_data.merge(event: 'message_created', content: content)
    AgentBotListener.instance.dispatch_bot_payload(agent_bot, payload)
    'tentado_mudo'
  rescue StandardError => e
    disable(key, "reenvio_agente_#{e.class.name.demodulize.underscore}") if key
  end

  # ---------- desativar ----------
  def disable(key, code, stage_id: nil)
    ev = events[key]
    return 'desativado' if ev['phase'] == 'desativado'

    ev.merge!('phase' => 'desativado', 'code' => code, 'closed_at' => now.iso8601)
    save_state! # antes das ações: aviso e nota saem uma vez só

    label = ensure_label!
    conversation.add_labels([label.title])
    note = create_note(ev)
    ensure_pipeline_card(stage_id)
    notify(note)
    log("desativado #{ev['type']} cod=#{code}")
    'desativado'
  end

  def ensure_label!
    label = Label.find_by(title: label_title) || Label.create!(title: label_title, color: '#DC2626',
                                                               description: 'IA desativada nesta conversa (vigia de falhas ou humano). Remova para reativar.',
                                                               show_on_sidebar: true)
    abi = agent_bot_inbox
    if abi && !Array(abi.ignored_label_ids).map(&:to_s).include?(label.id.to_s)
      abi.update!(ignored_label_ids: Array(abi.ignored_label_ids) + [label.id.to_s])
    end
    label
  end

  def create_note(ev)
    tried = Time.zone.parse(ev['tried_at']).in_time_zone('America/Sao_Paulo').strftime('%d/%m %H:%M')
    content = if ev['type'] == 'desqualificado'
                "[IA] O agente DESATIVOU a IA nesta conversa às #{tried}: lead totalmente desqualificado " \
                  "(motivo: #{ev['code']}). Ninguém precisa responder. Se foi engano, remova a etiqueta #{label_title} para reativar."
              else
                "[Vigia automático] A IA foi DESATIVADA nesta conversa: #{REASONS[ev['type']]} (código: #{ev['code']}). " \
                  "Foi feita 1 tentativa automática às #{tried} sem sucesso; nada mais será tentado automaticamente. " \
                  "Responda manualmente. Para reativar a IA, remova a etiqueta #{label_title}."
              end
    conversation.messages.create!(inbox: conversation.inbox, message_type: :outgoing, private: true,
                                  content: content, sender: agent_bot)
  rescue StandardError => e
    log("nota falhou #{e.class.name}")
    nil
  end

  # Garante o card no pipeline configurado; com target_stage (desqualificado -> Perdido), move o card para lá.
  def ensure_pipeline_card(target_stage = nil)
    pipeline_id = config['pipeline_id']
    stage_id = target_stage.presence || config['pipeline_stage_id']
    return if pipeline_id.blank? || stage_id.blank?

    item = PipelineItem.find_by(conversation_id: conversation.id, pipeline_id: pipeline_id, completed_at: nil)
    if item
      item.update!(pipeline_stage_id: stage_id, entered_at: now) if target_stage.present? && item.pipeline_stage_id.to_s != stage_id.to_s
    else
      PipelineItem.create!(pipeline_id: pipeline_id, pipeline_stage_id: stage_id, conversation: conversation,
                           contact: conversation.contact, entered_at: now)
    end
  rescue StandardError => e
    log("pipeline falhou #{e.class.name}")
  end

  def notify(note)
    User.where(id: Array(config['notify_user_ids'])).find_each do |user|
      NotificationBuilder.new(notification_type: 'conversation_mention', user: user, account: nil,
                              primary_actor: conversation, secondary_actor: note || agent_bot).perform
    rescue StandardError => e
      log("aviso falhou #{e.class.name}")
    end
  end

  def agent_bot_inbox
    @agent_bot_inbox ||= conversation.inbox.agent_bot_inbox
  end

  def log(text)
    Rails.logger.info("[FailureWatch] conversa=#{conversation.id.to_s.first(8)} #{text}")
  end
end
