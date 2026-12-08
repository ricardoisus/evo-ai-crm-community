# frozen_string_literal: true

# Settings screen of the CRA ad-entry qualification flow (welcome + profile questions).
class Api::V1::CraQualificationController < Api::V1::BaseController
  require_permissions({ inboxes: 'automation_rules.read', show: 'automation_rules.read', update: 'automation_rules.update' })

  before_action :require_admin
  before_action :load_inbox

  rescue_from ActiveRecord::RecordInvalid do |error|
    error_response(ApiErrorCodes::VALIDATION_ERROR, 'Configuração inválida', details: error.record.errors.full_messages,
                   status: :unprocessable_entity)
  end

  def inboxes
    boxes = Inbox.where(channel_type: 'Channel::Whatsapp').order(:name, :id).select { |box| CraQualification::Flow.cra?(box.channel) }
    success_response(data: boxes.map { |box| { 'id' => box.id, 'name' => box.name } })
  end

  def show
    success_response(data: payload)
  end

  def update
    config = @channel.provider_config.to_h.dup
    apply_enabled(config)
    apply_texts(config)
    @channel.update!(provider_config: config)
    success_response(data: payload)
  end

  private

  def apply_enabled(config)
    return unless params.key?(:enabled)

    enabled = ActiveModel::Type::Boolean.new.cast(params[:enabled])
    if enabled
      config['cra_qualification_since'] ||= Time.current.utc.iso8601
    else
      config.delete('cra_qualification_since')
    end
  end

  def apply_texts(config)
    return unless params[:texts].respond_to?(:permit)

    incoming = params[:texts].permit(*CraQualification::Interaction::TEXT_KEYS.keys).to_h
    custom = config['cra_qualification_texts'].is_a?(Hash) ? config['cra_qualification_texts'].dup : {}
    incoming.each do |key, value|
      text = value.to_s.strip
      if text.empty? || text == CraQualification::Interaction::TEXT_KEYS[key]
        custom.delete(key)
      elsif text.length > CraQualification::Interaction::MAX_TEXT_LENGTH
        raise ActiveRecord::RecordInvalid, invalid_record("#{key} too long")
      else
        custom[key] = text
      end
    end
    config['cra_qualification_texts'] = custom
  end

  def invalid_record(message)
    record = Inbox.new
    record.errors.add(:base, message)
    record
  end

  def payload
    since = CraQualification::Flow.enabled_since(@channel)
    {
      'inbox_id' => @inbox.id,
      'enabled' => since.present? && since <= Time.current,
      'since' => since&.utc&.iso8601,
      'entries_paused' => CraQualification::Flow.entries_paused?(@channel),
      'texts' => CraQualification::Interaction.texts(@channel),
      'defaults' => CraQualification::Interaction::TEXT_KEYS,
      'max_length' => CraQualification::Interaction::MAX_TEXT_LENGTH,
      'stats' => stats(since)
    }
  end

  # Sessions are one per conversation; "human" means the flow stepped aside (reply, expiry or unavailable).
  def stats(since)
    return { 'total' => 0, 'by_state' => {}, 'by_step' => {}, 'qualified' => 0, 'stuck' => 0 } unless since

    scope = CraQualificationSession.joins(:conversation).where(conversations: { inbox_id: @inbox.id }).where('cra_qualification_sessions.created_at >= ?', since)
    {
      'total' => scope.count,
      'by_state' => scope.group('cra_qualification_sessions.state').count,
      'by_step' => scope.group('cra_qualification_sessions.step').count,
      'qualified' => scope.where(qualified: true).count,
      'stuck' => scope.where(state: %w[pending inflight]).where('cra_qualification_sessions.updated_at < ?', 10.minutes.ago).count,
      'last_session_at' => scope.maximum('cra_qualification_sessions.created_at')&.utc&.iso8601
    }
  end

  def require_admin
    head :forbidden unless Current.user&.administrator?
  end

  def load_inbox
    return if action_name == 'inboxes'

    @inbox = Inbox.find_by(id: params[:inbox_id], channel_type: 'Channel::Whatsapp')
    @channel = @inbox&.channel
    head :not_found unless @channel && CraQualification::Flow.cra?(@channel)
  end
end
