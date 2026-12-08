# frozen_string_literal: true

class Automation < ApplicationRecord
  STATUSES = %w[draft test active paused].freeze
  TRIGGER_KINDS = %w[ad first_message keyword].freeze
  ACTION_TYPES = %w[move_to_stage add_labels cra_qualified handoff_human handoff_ai].freeze
  DESCRIPTION_MAX = 72

  belongs_to :inbox
  has_many :automation_sessions, dependent: :destroy

  validates :name, presence: true
  validates :status, inclusion: { in: STATUSES }
  validate :trigger_kind_valid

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
  end

  def trigger_kind_valid
    return if trigger.blank?

    errors.add(:trigger, 'invalid kind') unless trigger.is_a?(Hash) && TRIGGER_KINDS.include?(trigger['kind'])
  end
end
