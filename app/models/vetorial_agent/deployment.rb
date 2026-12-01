class VetorialAgent::Deployment < ApplicationRecord
  self.table_name = 'vetorial_agent_deployments'
  belongs_to :agent_bot
  belongs_to :active_revision, class_name: 'VetorialAgent::Revision', optional: true
  has_many :profiles, class_name: 'VetorialAgent::Profile', dependent: :restrict_with_exception
  has_many :revisions, class_name: 'VetorialAgent::Revision', dependent: :restrict_with_exception
  has_many :audits, class_name: 'VetorialAgent::Audit', dependent: :restrict_with_exception
  has_many :executions, class_name: 'VetorialAgent::Execution', dependent: :restrict_with_exception
  has_many :usages, class_name: 'VetorialAgent::Usage', dependent: :restrict_with_exception
  has_many :telemetry_events, class_name: 'VetorialAgent::TelemetryEvent', dependent: :restrict_with_exception
  has_many :runtime_statuses, class_name: 'VetorialAgent::RuntimeStatus', dependent: :restrict_with_exception
  validate :guard_ready_is_boot_owned

  def guard_ready_is_boot_owned
    errors.add(:guard_ready, 'é gravada somente pelo boot') if guard_ready_changed? && guard_ready
  end

  validates :slug, uniqueness: true, presence: true
  validates :control_source, inclusion: { in: %w[legacy_transition crm] }

  def self.for_conversation(conversation)
    joins(:active_revision).find_by("vetorial_agent_revisions.payload -> 'binding' -> 'inbox_ids' @> ?", [conversation.inbox_id.to_s].to_json)
  end

  def self.managed_bot?(id)
    id.present? && exists?(agent_bot_id: id)
  end

  def payload
    active_revision&.payload
  end

  def eligible?(conversation, role = 'atendimento')
    config = payload
    return false unless config && config['binding']['inbox_ids'].include?(conversation.inbox_id.to_s)
    return false unless conversation.inbox.channel.is_a?(Channel::Whatsapp) && conversation.inbox.channel.evolution_attached?
    phone = conversation.contact.phone_number.to_s
    activation = config['activation']
    mode = activation.fetch(role)
    return false unless phone.match?(/\A\+[1-9]\d{6,14}\z/) && !conversation.contact.blocked? &&
                        activation['internal_numbers'].exclude?(phone) && mode != 'off'
    return true if activation['allowlist'].include?(phone)

    mode == 'all' && new_contact?(conversation, activation['new_contacts_since'])
  end

  # The pilot list bypasses this on purpose: it is how the team tests the agent.
  def new_contact?(conversation, since)
    return true unless since
    # Anyone already in the sales pipeline may be answered, new or not.
    return true if VetorialAgent::PipelineCard.new(conversation).listed?
    return false if VetorialAgent::KnownContact.known?(self, conversation.contact.phone_number)

    !Message.joins(:conversation).where(conversations: { contact_id: conversation.contact_id })
            .where('messages.created_at < ?', Time.zone.at(since)).exists?
  end

  def command_current?(data)
    return true if control_source == 'legacy_transition' && data['revision'].nil?
    data['revision'] == payload['revision'] && data['policy_epoch'] == policy_epoch && data['sha256'] == active_revision.sha256
  end
end
