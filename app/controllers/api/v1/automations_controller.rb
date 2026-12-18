# frozen_string_literal: true

# Settings screen of the Typebot automations (create, test, activate, pause, history).
class Api::V1::AutomationsController < Api::V1::BaseController
  require_permissions({ index: 'automation_rules.read', show: 'automation_rules.read', inboxes: 'automation_rules.read',
                        sessions: 'automation_rules.read', create: 'automation_rules.create',
                        duplicate: 'automation_rules.create', update: 'automation_rules.update',
                        destroy: 'automation_rules.update', activate: 'automation_rules.update',
                        start_test: 'automation_rules.update', pause: 'automation_rules.update' })

  CHANNEL_TYPES = %w[Channel::Whatsapp Channel::Instagram].freeze
  EDITABLE = %w[name client inbox_id priority typebot_public_id wait_seconds expiry_seconds ai_handoff].freeze

  before_action :require_admin
  before_action :load_automation, only: %i[show update destroy activate start_test pause duplicate sessions]

  rescue_from ActiveRecord::RecordInvalid do |error|
    error_response(ApiErrorCodes::VALIDATION_ERROR, 'Configuração inválida', details: error.record.errors.full_messages,
                   status: :unprocessable_entity)
  end
  rescue_from ActiveRecord::StaleObjectError do
    error_response('CONFLICT', 'A automação foi alterada por outra pessoa. Recarregue a tela.', status: :conflict)
  end
  rescue_from Automations::InvalidOptions do |error|
    error_response(ApiErrorCodes::VALIDATION_ERROR, error.message, status: :unprocessable_entity)
  end

  def index
    automations = Automation.includes(:inbox).order(:created_at).to_a
    stats = Automations::Presenter.stats_by_automation(automations.map(&:id))
    overlaps = Automations::Presenter.overlaps(automations)
    success_response(data: { automations: automations.map { |a| present(a, stats[a.id], overlaps[a.id]) },
                             existing: existing_flows })
  end

  def show
    success_response(data: present_one(@automation))
  end

  def inboxes
    boxes = Inbox.where(channel_type: CHANNEL_TYPES).order(:name, :id).map do |box|
      limits = Automations::ChannelLimits.for(box)
      { 'id' => box.id, 'name' => box.name, 'channel_type' => box.channel_type, 'limits' => limits,
        'note' => box.channel_type == 'Channel::Instagram' ? 'Instagram usa botões (até 3 opções) ou carrossel sem imagem.' : nil }
    end
    success_response(data: boxes)
  end

  def create
    attrs = permitted_attributes
    return unless attrs

    automation = Automation.create!(attrs.merge(status: 'draft'))
    success_response(data: present_one(automation), status: :created)
  end

  def update
    attrs = permitted_attributes
    return unless attrs

    locked = @automation.status == 'active' ? attrs.keys.map(&:to_s) & Automations::Presenter::LOCKED_WHEN_ACTIVE : []
    return locked_response(locked) if locked.any?

    @automation.update!(attrs.merge(lock_version: params[:lock_version] || @automation.lock_version))
    success_response(data: present_one(@automation))
  end

  def destroy
    return transition_error('Só é possível excluir rascunhos.') unless @automation.status == 'draft'

    @automation.destroy!
    success_response(data: { 'id' => @automation.id })
  end

  def activate
    return transition_error('Não é possível ativar a partir de "ativa".') if @automation.status == 'active'

    replace = ActiveModel::Type::Boolean.new.cast(params[:replace_cra_triage])
    channel = @automation.inbox&.channel
    return transition_error('Só a caixa da CRA pode substituir a triagem fixa.') if replace && !cra_channel?(channel)

    Automation.transaction do
      @automation.activate!
      CraQualification::Flow.pause_entries!(channel) if replace
    end
    success_response(data: present_one(@automation))
  end

  def start_test
    return transition_error('Só rascunho ou pausada pode ir para teste.') unless %w[draft paused].include?(@automation.status)

    @automation.to_test!
    success_response(data: present_one(@automation))
  end

  def pause
    return transition_error('Só ativa ou em teste pode ser pausada.') unless %w[active test].include?(@automation.status)

    Automation.transaction do
      @automation.pause!
      channel = @automation.inbox&.channel
      CraQualification::Flow.resume_entries!(channel) if cra_channel?(channel) && ActiveModel::Type::Boolean.new.cast(params[:resume_cra_triage])
    end
    success_response(data: present_one(@automation))
  end

  def duplicate
    copy = Automation.create!(@automation.attributes.slice(*EDITABLE, 'trigger', 'actions', 'test_numbers', 'settings')
                                .merge('name' => "#{@automation.name} (cópia)", 'status' => 'draft'))
    success_response(data: present_one(copy), status: :created)
  end

  def sessions
    rows = @automation.automation_sessions.order(created_at: :desc).limit(50)
    success_response(data: rows.map { |s| Automations::Presenter.session(s) })
  end

  private

  def present(automation, stats, overlap)
    Automations::Presenter.automation(automation, stats: stats, overlap: overlap)
                          .merge('cra_triage' => cra_triage_state(automation))
  end

  def present_one(automation)
    stats = Automations::Presenter.stats_by_automation([automation.id])
    peers = Automation.where(status: 'active').to_a
    present(automation, stats[automation.id], Automations::Presenter.overlaps(peers | [automation])[automation.id])
  end

  def cra_channel?(channel)
    channel.is_a?(Channel::Whatsapp) && CraQualification::Flow.cra?(channel)
  end

  def cra_triage_state(automation)
    channel = automation.inbox&.channel
    return nil unless cra_channel?(channel)

    { 'entries_paused' => CraQualification::Flow.entries_paused?(channel),
      'open_sessions' => CraQualificationSession.where.not(state: %w[done human]).count }
  end

  def permitted_attributes
    attrs = params.permit(*EDITABLE).to_h
    attrs.merge!(shape_params)
    return render_invalid('Caixa inválida (use WhatsApp ou Instagram).') if attrs.key?('inbox_id') && !valid_inbox?(attrs['inbox_id'])

    attrs
  end

  def shape_params
    out = {}
    out['trigger'] = params[:trigger].permit(:kind, keywords: []).to_h if params[:trigger].respond_to?(:permit)
    out['settings'] = settings_param if params[:settings].respond_to?(:to_unsafe_h)
    out['test_numbers'] = Array(params[:test_numbers]).map { |n| n.to_s.gsub(/\D/, '') }.reject(&:blank?).uniq if params.key?(:test_numbers)
    if params[:actions].respond_to?(:to_unsafe_h)
      actions = params[:actions].to_unsafe_h
      out['actions'] = actions if actions.values.all? { |list| list.is_a?(Array) && list.all?(Hash) }
    end
    out
  end

  # Validated by Automation#settings_valid (unknown keys are refused there).
  def settings_param
    raw = params[:settings].to_unsafe_h
    if raw.key?('reminders')
      raw['reminders'] = Array(raw['reminders']).map do |r|
        r.respond_to?(:to_h) ? { 'after_seconds' => r.to_h['after_seconds'].to_i, 'text' => r.to_h['text'].to_s } : r
      end
    end
    raw['invalid_max'] = raw['invalid_max'].to_i if raw['invalid_max'].present?
    raw['human_keywords'] = Array(raw['human_keywords']).map(&:to_s) if raw.key?('human_keywords')
    %w[new_click_restarts idle_expiry].each { |k| raw[k] = ActiveModel::Type::Boolean.new.cast(raw[k]) == true if raw.key?(k) }
    raw['ai_takeover'] = ai_takeover_param(raw['ai_takeover']) if raw['ai_takeover'].respond_to?(:to_h)
    raw.reject { |_k, v| v.nil? || v == '' || v == [] }
  end

  # `since` is the server's (Automation#stamp_ai_takeover); hours arrive as text from the form.
  def ai_takeover_param(value)
    cfg = value.to_h.except('since').reject { |_k, v| v.nil? || v == '' }
    %w[quiet_start quiet_end].each { |k| cfg[k] = cfg[k].to_i if cfg[k].to_s.match?(/\A\d{1,2}\z/) }
    cfg['agent_reminders'] = ActiveModel::Type::Boolean.new.cast(cfg['agent_reminders']) == true if cfg.key?('agent_reminders')
    # An all-blank block must reach the validation instead of silently switching the takeover off.
    value.to_h.any? ? cfg.presence || { 'closing_text' => '' } : nil
  end

  def valid_inbox?(id)
    Inbox.exists?(id: id, channel_type: CHANNEL_TYPES)
  end

  def render_invalid(message)
    error_response(ApiErrorCodes::VALIDATION_ERROR, message, status: :unprocessable_entity)
    nil
  end

  def locked_response(fields)
    error_response(ApiErrorCodes::VALIDATION_ERROR,
                   'Automação ativa: duplique, teste a cópia e troque. Campos travados: ' + fields.join(', '),
                   status: :unprocessable_entity)
  end

  def transition_error(message)
    error_response(ApiErrorCodes::VALIDATION_ERROR, message, status: :unprocessable_entity)
  end

  # Read-only overview of what already answers conversations (the CRA triage).
  def existing_flows
    Inbox.where(channel_type: 'Channel::Whatsapp').filter_map do |box|
      since = CraQualification::Flow.enabled_since(box.channel)
      next unless CraQualification::Flow.cra?(box.channel)

      { 'kind' => 'cra_triage', 'name' => 'Triagem de anúncios (CRA)', 'inbox_id' => box.id, 'inbox_name' => box.name,
        'enabled' => since.present? && since <= Time.current, 'editable' => false }
    end
  end

  def require_admin
    head :forbidden unless Current.user&.administrator?
  end

  def load_automation
    @automation = Automation.find_by(id: params[:id])
    head :not_found unless @automation
  end
end
