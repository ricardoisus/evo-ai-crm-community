# frozen_string_literal: true

class Automation < ApplicationRecord
  STATUSES = %w[draft test active paused].freeze
  TRIGGER_KINDS = %w[ad first_message keyword].freeze
  ACTION_TYPES = %w[move_to_stage add_labels cra_qualified handoff_human handoff_ai webhook].freeze
  SETTING_KEYS = %w[reminders invalid_reply_text invalid_max human_keywords human_reply_text new_click_restarts
                    idle_expiry abandon_webhook ai_takeover].freeze
  AI_KEYS = %w[closing_text instructions model quiet_start quiet_end since agent_reminders reminder_facts].freeze
  AI_QUIET = { 'quiet_start' => 21, 'quiet_end' => 8 }.freeze
  AI_EXPIRY = 7.days
  REMINDERS_MAX = 5
  TEXT_MAX = 1024
  DESCRIPTION_MAX = 72

  belongs_to :inbox
  has_many :automation_sessions, dependent: :destroy

  validates :name, presence: true
  validates :status, inclusion: { in: STATUSES }
  validate :trigger_kind_valid
  validate :settings_valid
  before_validation :stamp_ai_takeover

  # --- Flow settings (all optional; empty keeps the original behaviour) ----

  def setting(key)
    (settings || {})[key.to_s]
  end

  # [[seconds_after_last_answer, text], ...] in order.
  def reminders
    Array(setting('reminders')).map { |r| [r['after_seconds'].to_i, r['text'].to_s] }
  end

  def invalid_reply_text
    setting('invalid_reply_text').to_s.strip.presence
  end

  def invalid_max
    setting('invalid_max').present? ? setting('invalid_max').to_i.clamp(1, 10) : 3
  end

  def human_keywords
    Array(setting('human_keywords')).map { |k| I18n.transliterate(k.to_s.downcase).squish }.reject(&:blank?)
  end

  def human_reply_text
    setting('human_reply_text').to_s.strip.presence
  end

  def new_click_restarts?
    setting('new_click_restarts') == true
  end

  # Notice for leads that stop answering or show confusion: { url, token, after_seconds, signals_limit } or nil.
  def abandon_webhook
    cfg = setting('abandon_webhook')
    return unless cfg.is_a?(Hash) && cfg['url'].to_s.start_with?('https://')

    { 'url' => cfg['url'], 'token' => cfg['token'].to_s,
      'after_seconds' => cfg['after_seconds'].present? ? cfg['after_seconds'].to_i : 12.hours.to_i,
      'signals_limit' => cfg['signals_limit'].present? ? cfg['signals_limit'].to_i : 3 }
  end

  # AI takeover of the reminders and of typed or recorded answers:
  # { closing_text, instructions, model, quiet_start, quiet_end, since, agent_reminders, reminder_facts } or nil.
  def ai_takeover
    cfg = setting('ai_takeover')
    AI_QUIET.merge(cfg.compact) if cfg.is_a?(Hash) && cfg.present?
  end

  # Only sessions opened after the takeover was switched on: older conversations receive nothing.
  def ai_session?(session)
    since = ai_takeover&.dig('since')
    since.present? && session.created_at >= Time.iso8601(since)
  end

  def idle_expiry?
    setting('idle_expiry') == true
  end

  def activate!(now = Time.current)
    change_status!('active', now)
  end

  def to_test!(now = Time.current)
    change_status!('test', now)
  end

  def pause!
    transaction do
      update!(status: 'paused')
      automation_sessions.open_sessions.update_all(state: 'human', updated_at: Time.current)
    end
  end

  def validate_options!(options)
    list = Array(options)
    limits = Automations::ChannelLimits.for(inbox)
    raise Automations::InvalidOptions, 'no options' if list.empty?
    raise Automations::InvalidOptions, "too many options (max #{limits[:choice_max]})" if list.size > limits[:choice_max]

    title_max = Automations::ChannelLimits.title_max_for(limits, list.size)
    list.each do |option|
      option = option.with_indifferent_access
      title = option[:title].to_s
      raise Automations::InvalidOptions, "title blank" if title.blank?
      raise Automations::InvalidOptions, "title too long (max #{title_max})" if title.length > title_max
      # Only list rows show a description; buttons ignore it.
      if list.size > limits[:button_max] && option[:description].to_s.length > DESCRIPTION_MAX
        raise Automations::InvalidOptions, "description too long (max #{DESCRIPTION_MAX})"
      end
    end
    true
  end

  private

  # `since` belongs to the server: kept while the takeover stays on, renewed when it is switched on again.
  def stamp_ai_takeover
    cfg = settings.is_a?(Hash) ? settings['ai_takeover'] : nil
    return unless cfg.is_a?(Hash) && cfg.present?

    previous = settings_was.is_a?(Hash) ? settings_was.dig('ai_takeover', 'since') : nil
    self.settings = settings.merge('ai_takeover' => cfg.merge('since' => previous || Time.current.utc.iso8601))
  end

  def change_status!(status, now)
    self.status = status
    validate_activation!
    self.activated_at = now
    save!
  end

  def validate_activation!
    errors.add(:typebot_public_id, :blank) if typebot_public_id.blank?
    errors.add(:inbox, :blank) if inbox.blank?
    validate_actions
    raise ActiveRecord::RecordInvalid, self if errors.any?
  end

  def validate_actions
    unless actions.is_a?(Hash)
      errors.add(:actions, 'must be a hash')
      return
    end
    actions.each do |outcome, list|
      unless list.is_a?(Array)
        errors.add(:actions, "#{outcome} must be a list")
        next
      end
      list.each { |action| validate_action(outcome, action) }
    end
  end

  def validate_action(outcome, action)
    type = action.is_a?(Hash) ? action['type'] : nil
    return errors.add(:actions, "#{outcome}: invalid type #{type.inspect}") unless ACTION_TYPES.include?(type)

    errors.add(:actions, "#{outcome}: move_to_stage needs stage_id") if type == 'move_to_stage' && action['stage_id'].blank?
    errors.add(:actions, "#{outcome}: add_labels needs labels list") if type == 'add_labels' && !(action['labels'].is_a?(Array) && action['labels'].any?)
    errors.add(:actions, "#{outcome}: webhook needs an https url") if type == 'webhook' && !action['url'].to_s.match?(%r{\Ahttps://\S+\z})
  end

  def settings_valid # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
    return errors.add(:settings, 'must be a hash') unless settings.is_a?(Hash)

    unknown = settings.keys - SETTING_KEYS
    errors.add(:settings, "unknown keys: #{unknown.join(', ')}") if unknown.any?
    list = settings['reminders']
    if list.present?
      if !list.is_a?(Array) || list.size > REMINDERS_MAX
        errors.add(:settings, "reminders: up to #{REMINDERS_MAX}")
      else
        list.each do |r|
          ok = r.is_a?(Hash) && r['after_seconds'].to_i >= 60 && r['text'].to_s.strip.present? && r['text'].to_s.length <= TEXT_MAX
          errors.add(:settings, 'reminders: each needs after_seconds >= 60 and a text') unless ok
        end
        times = list.map { |r| r.is_a?(Hash) ? r['after_seconds'].to_i : 0 }
        errors.add(:settings, 'reminders: times must increase') unless times == times.sort && times.uniq.size == times.size
      end
    end
    %w[invalid_reply_text human_reply_text].each do |key|
      errors.add(:settings, "#{key}: max #{TEXT_MAX}") if settings[key].to_s.length > TEXT_MAX
    end
    errors.add(:settings, 'invalid_max: 1 to 10') if settings['invalid_max'].present? && !settings['invalid_max'].to_i.between?(1, 10)
    validate_abandon_webhook
    validate_ai_takeover
    errors.add(:settings, 'human_keywords must be a list') if settings.key?('human_keywords') && !settings['human_keywords'].is_a?(Array)
  end

  def validate_ai_takeover # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
    cfg = settings['ai_takeover']
    return if cfg.blank?
    return errors.add(:settings, 'ai_takeover must be a hash') unless cfg.is_a?(Hash)

    unknown = cfg.keys - AI_KEYS
    errors.add(:settings, "ai_takeover: unknown keys: #{unknown.join(', ')}") if unknown.any?
    errors.add(:settings, 'ai_takeover needs the reminders') if Array(settings['reminders']).empty?
    errors.add(:settings, 'ai_takeover needs a closing text') if cfg['closing_text'].to_s.strip.blank?
    errors.add(:settings, "ai_takeover: closing_text max #{TEXT_MAX}") if cfg['closing_text'].to_s.length > TEXT_MAX
    errors.add(:settings, 'ai_takeover: instructions max 2000') if cfg['instructions'].to_s.length > 2000
    errors.add(:settings, 'ai_takeover: reminder_facts max 2000') if cfg['reminder_facts'].to_s.length > 2000
    errors.add(:settings, 'ai_takeover: agent_reminders must be true or false') unless [nil, true, false].include?(cfg['agent_reminders'])
    errors.add(:settings, 'ai_takeover: model max 100') if cfg['model'].to_s.length > 100
    AI_QUIET.each_key do |key|
      errors.add(:settings, "ai_takeover: #{key} 0 to 23") unless cfg[key].nil? || (cfg[key].is_a?(Integer) && cfg[key].between?(0, 23))
    end
    errors.add(:settings, 'ai_takeover only works on WhatsApp') unless inbox&.channel_type == 'Channel::Whatsapp'
  end

  def validate_abandon_webhook
    cfg = settings['abandon_webhook']
    return if cfg.blank?
    return errors.add(:settings, 'abandon_webhook must be a hash') unless cfg.is_a?(Hash)

    errors.add(:settings, 'abandon_webhook needs an https url') unless cfg['url'].to_s.match?(%r{\Ahttps://\S+\z})
    errors.add(:settings, 'abandon_webhook: after_seconds >= 60') if cfg['after_seconds'].present? && cfg['after_seconds'].to_i < 60
    return unless cfg['signals_limit'].present? && !cfg['signals_limit'].to_i.between?(1, 10)

    errors.add(:settings, 'abandon_webhook: signals_limit 1 to 10')
  end

  def trigger_kind_valid
    return if trigger.blank?

    errors.add(:trigger, 'invalid kind') unless trigger.is_a?(Hash) && TRIGGER_KINDS.include?(trigger['kind'])
  end
end
