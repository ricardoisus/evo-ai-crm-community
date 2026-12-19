# frozen_string_literal: true

# API da tela /social-selling: tudo o que o ciclo do Instagram faz é visível e controlável aqui.
class Api::V1::SocialSellingController < Api::V1::BaseController
  require_permissions({
                        inboxes: 'automation_rules.read', show: 'automation_rules.read', update: 'automation_rules.update',
                        pause: 'automation_rules.update', resume: 'automation_rules.update', run: 'automation_rules.update',
                        prospects: 'automation_rules.read', create_prospects: 'automation_rules.create', prospect: 'automation_rules.read',
                        update_prospect: 'automation_rules.update', retriage: 'automation_rules.update', approve: 'automation_rules.update',
                        skip: 'automation_rules.update', send_now: 'automation_rules.update', mark_sent: 'automation_rules.update',
                        destroy_prospect: 'automation_rules.delete', connection: 'automation_rules.read',
                        confirm_connection: 'automation_rules.update', sync_followers: 'automation_rules.update',
                        sync_direct: 'automation_rules.update',
                        lost: 'automation_rules.read', check_opening: 'automation_rules.update'
                      })

  STATUS_ORDER = SocialSellingProspect::STATUSES
  MAX_BATCH = 200

  before_action :require_admin
  before_action :load_setting, except: :inboxes
  before_action :load_prospect, only: %i[prospect update_prospect retriage approve skip send_now mark_sent destroy_prospect check_opening]

  rescue_from ActiveRecord::RecordInvalid do |error|
    error_response(ApiErrorCodes::VALIDATION_ERROR, 'Dados inválidos', details: error.record.errors.full_messages,
                                                                       status: :unprocessable_entity)
  end

  def inboxes
    settings = SocialSellingSetting.all.index_by(&:inbox_id)
    data = Inbox.where(channel_type: 'Channel::Instagram').order(:name).map do |box|
      s = settings[box.id]
      { id: box.id, name: box.name, configured: s.present?, enabled: s&.enabled? || false }
    end
    success_response(data: data)
  end

  def show
    success_response(data: overview)
  end

  def update
    attrs = params.require(:settings).permit(:enabled, :auto_approach, :hours_start, :hours_end, :max_openings_per_day,
                                             :max_followups_per_day, :followup_after_hours, :max_followups, :ig_business_id,
                                             :model, :pipeline_id, :follower_sync_enabled, :follower_sync_minutes,
                                             :follower_full_read_hours, :browser_openings_per_day, :exclude_usernames, :remote_login_url,
                                             :comment_trigger_enabled, :story_trigger_enabled, :comment_public_reply_enabled,
                                             :comment_private_reply, :comment_button_title,
                                             :diagnostic_reminder_hours, :diagnostic_reminder_text,
                                             comment_keywords: [], comment_public_replies: [], comment_only_usernames: [],
                                             opening_interval_min: [], followup_interval_min: [],
                                             followup_messages: %w[1 2 3], stage_ids: SocialSelling::Pipeline::STAGES,
                                             notify_user_ids: [], exclude_usernames: [], lead_test_usernames: []).to_h
    enabled = attrs.delete('enabled')
    config = (@setting.config || {}).merge(cast_config(attrs))
    config['sender_user_id'] ||= Current.user&.id
    @setting.config = config
    unless enabled.nil?
      @setting.enabled = ActiveModel::Type::Boolean.new.cast(enabled)
      @setting.paused_reason = nil if @setting.enabled
    end
    @setting.save!
    success_response(data: overview)
  end

  def pause
    @setting.update!(paused_reason: params[:reason].presence || "Pausado por #{Current.user&.name || 'usuário'}")
    success_response(data: overview)
  end

  def resume
    state = (@setting.state || {}).merge('consecutive_errors' => 0)
    @setting.update!(paused_reason: nil, enabled: true, state: state)
    success_response(data: overview)
  end

  def run
    success_response(data: SocialSelling::Cycle.new(@setting).step)
  end

  def prospects
    scope = prospect_scope
    scope = scope.where(status: params[:status].to_s.split(',')) if params[:status].present?
    scope = scope.where(origin: params[:origin].to_s.split(',')) if params[:origin].present?
    scope = scope.where(opening_channel: params[:opening_channel].to_s.split(',')) if params[:opening_channel].present?
    scope = scope.where(opening_uncertain: true) if ActiveModel::Type::Boolean.new.cast(params[:uncertain])
    if params[:situation].present?
      statuses = params[:situation].to_s.split(',').flat_map { |sit| SocialSellingProspect::SITUATIONS[sit] || [] }
      scope = scope.where(status: statuses)
    end
    if params[:q].present?
      q = "%#{ActiveRecord::Base.sanitize_sql_like(params[:q].to_s.downcase.delete_prefix('@'))}%"
      scope = scope.where('username ILIKE ? OR display_name ILIKE ?', q, q)
    end
    page = [params[:page].to_i, 1].max
    per_page = params[:per_page].to_i.clamp(1, 100)
    per_page = 50 if params[:per_page].blank?
    total = scope.count
    items = scope.order(updated_at: :desc).offset((page - 1) * per_page).limit(per_page).includes(:conversation)
    success_response(data: items.map { |p| prospect_data(p, events: false) }, meta: { total: total, page: page, per_page: per_page })
  end

  def create_prospects
    origin = SocialSellingProspect::ORIGINS.include?(params[:origin]) ? params[:origin] : 'novo_seguidor'
    names = params[:usernames].to_s.split(/[\s,;]+/).map { |u| SocialSellingProspect.normalize(u) }.compact_blank.uniq.first(MAX_BATCH)
    created = []
    skipped = []
    names.each do |name|
      p = prospect_scope.new(username: name, origin: origin, profile_notes: params[:profile_notes].presence,
                             created_by_id: Current.user&.id)
      p.add_event('criado', "Adicionado (#{origin}) por #{Current.user&.name || 'usuário'}")
      SocialSelling::Sender.new(@setting).link(p) # já mostra contato, conversa e janela de 24 h, se a pessoa já escreveu
      if p.save
        created << p
      else
        skipped << { username: name, reason: p.errors.full_messages.to_sentence }
      end
    end
    success_response(data: { created: created.map { |p| prospect_data(p) }, skipped: skipped }, status: :created)
  end

  def prospect
    success_response(data: prospect_data(@prospect))
  end

  def update_prospect
    attrs = params.permit(:opening_message, :profile_notes, :display_name).to_h
    if attrs.key?('opening_message') && @prospect.approached_at.present? && attrs['opening_message'] != @prospect.opening_message
      # já enviada ou em envio (verificando_envio repete o mesmo texto com a mesma chave): o texto não muda mais
      return conflict('A abertura já foi enviada ou está sendo enviada: a mensagem não pode mais ser editada')
    end
    if attrs.key?('opening_message')
      reason = SocialSelling::OpeningWriter.invalid_reason(attrs['opening_message'])
      return error_response(ApiErrorCodes::VALIDATION_ERROR, "Mensagem fora das regras (#{reason})", status: :unprocessable_entity) if
        reason && %w[tamanho conteudo_proibido vazamento_interno].include?(reason)
    end
    @prospect.assign_attributes(attrs)
    # escrita à mão: vale como está (não é refeita pelas regras novas antes do envio)
    @prospect.dossier = (@prospect.dossier || {}).merge('abertura_versao' => SocialSelling::OpeningWriter::MANUAL) if
      attrs['opening_message'].present?
    @prospect.add_event('editado', "Editado por #{Current.user&.name || 'usuário'}: #{attrs.keys.join(', ')}")
    @prospect.save!
    success_response(data: prospect_data(@prospect))
  end

  def retriage
    return conflict('Já abordado: a triagem não muda mais a conversa') if @prospect.approached_at.present?

    @prospect.update!(opening_message: nil) if params[:regenerate_message]
    SocialSelling::Cycle.new(@setting).triage!(@prospect)
    success_response(data: prospect_data(@prospect.reload))
  end

  def approve
    return conflict('Já abordado') if @prospect.approached_at.present?
    return conflict('Já tem conversa em andamento com a conta: nenhuma primeira mensagem') if @prospect.status == SocialSelling::ExistingConversation::STATUS

    @prospect.force_approach = true
    @prospect.decision = 'abordar'
    @prospect.decision_reason = "Aprovado manualmente por #{Current.user&.name || 'usuário'}"
    triaged = @prospect.dossier.present? && !@prospect.dossier['pendente_navegador']
    @prospect.status = triaged ? 'triado' : 'pendente_triagem'
    @prospect.clear_lost
    SocialSelling::Pipeline.reopen(@setting, @prospect) # "Abordar mesmo assim" tira o card de Perdido
    SocialSelling::OpeningWriter.new(@setting).assign(@prospect) if triaged && !SocialSelling::OpeningWriter.current?(@prospect)
    @prospect.add_event('aprovado', @prospect.decision_reason)
    @prospect.save!
    success_response(data: prospect_data(@prospect))
  end

  def skip
    @prospect.status = 'pulado'
    @prospect.add_event('pulado', params[:reason].presence || "Pulado por #{Current.user&.name || 'usuário'}")
    @prospect.save!
    success_response(data: prospect_data(@prospect))
  end

  # Envia a abertura agora (fora da fila e do intervalo). Respeita janela de 24 h, etiqueta ia-desativada e,
  # salvo ignore_hours, o horário comercial.
  def send_now
    return conflict('Já abordado') if @prospect.approached_at.present?
    return conflict('Já tem conversa em andamento com a conta: nenhuma primeira mensagem') if @prospect.status == SocialSelling::ExistingConversation::STATUS
    return conflict('Fora do horário de envio') unless @setting.in_business_hours? || ActiveModel::Type::Boolean.new.cast(params[:ignore_hours])

    cycle = SocialSelling::Cycle.new(@setting)
    cycle.triage!(@prospect) if @prospect.dossier.blank?
    @prospect.reload
    @prospect.update!(force_approach: true, status: 'triado') if @prospect.status == 'nao_abordar'
    result = cycle.open!(@prospect, manual: true, browser_async: true)
    success_response(data: prospect_data(@prospect.reload), meta: { result: result })
  end

  def mark_sent
    return conflict('Já abordado') if @prospect.approached_at.present?

    now = Time.current
    @prospect.assign_attributes(status: 'abordado', approached_at: now, last_outgoing_at: now, opening_channel: 'manual')
    @prospect.add_event('abertura', "Abertura enviada à mão por #{Current.user&.name || 'usuário'}")
    @prospect.save!
    success_response(data: prospect_data(@prospect))
  end

  def destroy_prospect
    @prospect.destroy!
    head :no_content
  end

  # Envio incerto pelo navegador conferido no Instagram: sent=true confirma; sent=false = não saiu (vai para envio
  # manual com a mensagem pronta; nunca volta sozinho para o navegador, para não arriscar mensagem dupla).
  def check_opening
    return conflict('Nada a conferir') unless @prospect.opening_uncertain

    sent = ActiveModel::Type::Boolean.new.cast(params[:sent])
    @prospect.opening_uncertain = false
    if sent
      @prospect.add_event('conferido', "Abertura conferida no Instagram por #{Current.user&.name || 'usuário'}: saiu")
    else
      @prospect.assign_attributes(status: 'abordagem_manual', approached_at: nil, last_outgoing_at: nil, opening_channel: nil)
      @prospect.add_event('conferido', "Abertura conferida por #{Current.user&.name || 'usuário'}: não saiu; enviar à mão")
    end
    @prospect.save!
    success_response(data: prospect_data(@prospect))
  end

  # Estado da conexão com o navegador do homelab (consulta o GET /status do gateway) e da leitura de seguidores.
  def connection
    SocialSelling::Browser.check!(@setting.reload, force: true)
    success_response(data: connection_data(@setting.reload))
  end

  # "Já resolvi, retomar": POST /session/confirm no gateway; sessão ok -> aberturas pelo navegador voltam.
  def confirm_connection
    SocialSelling::Browser.check!(@setting.reload, confirm: true)
    success_response(data: connection_data(@setting.reload))
  end

  # "Ler seguidores agora": leitura completa em segundo plano (leva ~30 s no navegador).
  def sync_followers
    return conflict('Configure no servidor o endereço (SOCIAL_SELLING_GATEWAY_URL, https) e o token do navegador') unless SocialSelling::Gateway.configured?(@setting)

    SocialSelling::FollowerSyncJob.perform_later(@setting.inbox_id, true)
    success_response(data: connection_data(@setting), status: :accepted)
  end

  # "Ler conversas do Direct": lista de conversas existentes em segundo plano (quem já conversa sai da fila).
  def sync_direct
    return conflict('Configure no servidor o endereço (SOCIAL_SELLING_GATEWAY_URL, https) e o token do navegador') unless SocialSelling::Gateway.configured?(@setting)

    SocialSelling::DirectSyncJob.perform_later(@setting.inbox_id)
    success_response(data: connection_data(@setting), status: :accepted)
  end

  # Aba Perdidos: fora do ICP ou perdido depois, com motivo e data (mais recentes primeiro).
  def lost
    scope = prospect_scope.where(status: SocialSellingProspect::SITUATIONS['perdidos'])
    scope = scope.where(origin: params[:origin].to_s.split(',')) if params[:origin].present?
    page = [params[:page].to_i, 1].max
    per_page = params[:per_page].present? ? params[:per_page].to_i.clamp(1, 100) : 50
    total = scope.count
    items = scope.order(Arel.sql('COALESCE(lost_at, updated_at) DESC')).offset((page - 1) * per_page).limit(per_page).includes(:conversation)
    success_response(data: items.map { |p| prospect_data(p, events: false) }, meta: { total: total, page: page, per_page: per_page })
  end

  private

  def require_admin
    head :forbidden unless Current.user&.administrator?
  end

  def conflict(message)
    error_response('conflict', message, status: :conflict)
  end

  def load_setting
    inbox = Inbox.find_by(id: params[:inbox_id], channel_type: 'Channel::Instagram')
    return head :not_found unless inbox

    @setting = SocialSellingSetting.find_or_create_by!(inbox_id: inbox.id)
  end

  def load_prospect
    @prospect = prospect_scope.find(params[:id])
  end

  def prospect_scope
    SocialSellingProspect.where(inbox_id: @setting.inbox_id)
  end

  def cast_config(attrs)
    ints = %w[hours_start hours_end max_openings_per_day max_followups_per_day max_followups follower_sync_minutes
              browser_openings_per_day]
    attrs.each_with_object({}) do |(k, v), out|
      out[k] = if ints.include?(k) then v.to_i
               elsif %w[followup_after_hours follower_full_read_hours diagnostic_reminder_hours].include?(k) then v.to_f
               elsif k.end_with?('_interval_min') then Array(v).map(&:to_f).first(2)
               elsif %w[auto_approach follower_sync_enabled comment_trigger_enabled story_trigger_enabled
                        comment_public_reply_enabled].include?(k)
                 ActiveModel::Type::Boolean.new.cast(v)
               elsif %w[comment_keywords comment_public_replies].include?(k) then Array(v).map { |t| t.to_s.strip }.compact_blank.uniq
               elsif %w[comment_private_reply comment_button_title diagnostic_reminder_text].include?(k) then v.to_s.strip
               elsif k == 'remote_login_url' then v.to_s.strip.presence
               elsif %w[exclude_usernames lead_test_usernames comment_only_usernames].include?(k)
                 (v.is_a?(Array) ? v : v.to_s.split(/[\s,;]+/)).map { |u| SocialSellingProspect.normalize(u) }.compact_blank.uniq
               elsif k == 'followup_messages' then v.to_h.transform_values { |t| t.to_s.strip }
               else
                 v
               end
    end
  end

  def overview
    cfg = @setting.cfg
    counts = prospect_scope.group(:status).count
    by_origin = prospect_scope.group(:origin).count
    by_channel = prospect_scope.where.not(opening_channel: nil).group(:opening_channel).count
    approached = prospect_scope.where.not(approached_at: nil)
    total_approached = approached.count
    replied = approached.where(status: %w[respondeu ganho perdido ia_desativada]).where.not(last_incoming_at: nil)
                        .where('last_incoming_at > approached_at').count
    bot = @setting.agent_bot
    abi = @setting.agent_bot_inbox
    counters = @setting.counters
    {
      settings: cfg.slice(*SocialSellingSetting::EDITABLE).merge(
        'enabled' => @setting.enabled?, 'paused_reason' => @setting.paused_reason, 'timezone' => SocialSellingSetting::TIMEZONE
      ),
      health: {
        graph_token: SocialSelling::ProfileFetcher.available?(@setting),
        agent: bot && { id: bot.id, name: bot.name },
        agent_key: SocialSelling::Llm.new(@setting).available?,
        failure_watch: abi.respond_to?(:failure_watch) && AgentBots::FailureWatchService.enabled?((abi.failure_watch || {}).to_h.stringify_keys),
        in_business_hours: @setting.in_business_hours?,
        next_send_at: @setting.next_send_at&.iso8601,
        last_run_at: @setting.last_run_at&.iso8601,
        last_run_result: @setting.last_run_result
      },
      connection: connection_data(@setting),
      stats: {
        today: { openings: counters['openings'].to_i, followups: counters['followups'].to_i,
                 browser_openings: counters['browser_openings'].to_i, limit_browser_openings: cfg['browser_openings_per_day'],
                 limit_openings: cfg['max_openings_per_day'], limit_followups: cfg['max_followups_per_day'],
                 consecutive_errors: counters['consecutive_errors'].to_i },
        by_status: STATUS_ORDER.index_with { |s| counts[s].to_i },
        by_situation: SocialSellingProspect::SITUATIONS.transform_values { |list| list.sum { |s| counts[s].to_i } },
        by_origin: SocialSellingProspect::ORIGINS.index_with { |o| by_origin[o].to_i },
        by_opening_channel: SocialSellingProspect::OPENING_CHANNELS.index_with { |c| by_channel[c].to_i },
        uncertain_openings: prospect_scope.where(opening_uncertain: true).count,
        funnel: { abordados: total_approached, responderam: replied, ganhos: counts['ganho'].to_i, perdidos: counts['perdido'].to_i,
                  taxa_resposta: total_approached.zero? ? 0 : (replied.to_f / total_approached).round(3) }
      }
    }
  end

  # Sem chamada ao gateway: o que está gravado em state (GET connection consulta o /status na hora).
  def connection_data(setting)
    cfg = setting.cfg
    browser = setting.state_for('browser')
    sync = setting.state_for('follower_sync')
    {
      gateway: { configured: SocialSelling::Gateway.configured?(setting), url: SocialSelling::Gateway.base_url,
                 url_set: ENV.fetch('SOCIAL_SELLING_GATEWAY_URL', '').strip.present?,
                 token_set: SocialSelling::Gateway.token.present?, remote_login_url: cfg['remote_login_url'] },
      browser: browser.slice('session', 'account', 'reachable', 'busy', 'checked_at', 'gateway_checked_at', 'last_error',
                             'last_error_at', 'paused_at', 'resumed_at', 'detail')
                      .merge('paused' => browser['paused'] == true, 'motivo' => browser['motivo'],
                             'motivo_text' => browser['motivo'].present? ? SocialSelling::Browser.motivo_text(browser['motivo']) : nil,
                             'manual_resume' => browser['manual_resume'] == true,
                             'openings_today' => setting.counters['browser_openings'].to_i,
                             'openings_limit' => cfg['browser_openings_per_day']),
      follower_sync: sync.slice('last_check_at', 'next_check_at', 'last_count', 'count_error', 'last_full_read_at',
                                'last_full_read_count', 'known_count', 'pending_new', 'queue_size', 'last_imported',
                                'total_imported', 'imported_at', 'last_result', 'last_error', 'last_error_at',
                                'last_partial_read_at', 'partial_reason', 'partial_count')
                         .merge('enabled' => cfg['follower_sync_enabled'] == true,
                                'running' => (setting.state || {})['follower_sync_until'].present?,
                                'next_full_read_at' => next_full_read_at(setting, sync)),
      direct_sync: setting.state_for('direct_sync')
                          .slice('last_read_at', 'last_complete_at', 'count', 'complete', 'motivo', 'marked', 'total_known',
                                 'last_result', 'last_error', 'last_error_at', 'next_at')
                          .merge('enabled' => cfg['direct_sync_enabled'] == true,
                                 'running' => (setting.state || {})[SocialSelling::DirectSync::LOCK].present?,
                                 'fresh' => SocialSelling::DirectSync.fresh?(setting))
    }
  end

  def next_full_read_at(setting, sync)
    return if sync['last_full_read_at'].blank?

    (Time.zone.parse(sync['last_full_read_at']) + setting[:follower_full_read_hours].to_f.hours).iso8601
  end

  def prospect_data(p, events: true)
    max = @setting[:max_followups].to_i
    next_followup = if p.status == 'abordado' && p.last_outgoing_at && p.followups_sent < max
                      @setting.business_time(p.last_outgoing_at + @setting[:followup_after_hours].to_f.hours).iso8601
                    end
    data = {
      id: p.id, username: p.username, display_name: p.display_name, origin: p.origin, status: p.status,
      decision: p.decision, decision_reason: p.decision_reason, dossier: p.dossier, profile_notes: p.profile_notes,
      opening_message: p.opening_message, conversation_id: p.conversation_id,
      conversation_display_id: p.conversation&.display_id, followups_sent: p.followups_sent, max_followups: max,
      next_followup_at: next_followup, last_outgoing_at: p.last_outgoing_at&.iso8601, last_incoming_at: p.last_incoming_at&.iso8601,
      window_open: p.window_open?, window_closes_at: p.window_closes_at&.iso8601, approached_at: p.approached_at&.iso8601,
      outcome: p.outcome, pipeline_stage: p.pipeline_stage, error_code: p.error_code,
      situation: SocialSellingProspect::SITUATIONS.find { |_k, list| list.include?(p.status) }&.first,
      opening_channel: p.opening_channel, opening_uncertain: p.opening_uncertain, is_private: p.is_private,
      followed_at: p.followed_at&.iso8601, lost_at: p.lost_at&.iso8601, lost_reason: p.lost_reason,
      contact_id: p.contact_id, pipeline_item_id: p.pipeline_item_id,
      created_at: p.created_at&.iso8601, updated_at: p.updated_at&.iso8601
    }
    data[:events] = Array(p.events).reverse if events
    data
  end
end
