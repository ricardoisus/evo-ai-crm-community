# Uma pessoa a abordar no Instagram pelo Social Selling (novo seguidor, lista ou cadastro manual).
class SocialSellingProspect < ApplicationRecord
  STATUSES = %w[pendente_triagem triado nao_abordar abordagem_manual abordado respondeu ganho perdido sem_janela
                ia_desativada pulado erro].freeze
  ORIGINS = %w[novo_seguidor lista manual teste].freeze
  ACTIVE = %w[abordado respondeu].freeze
  KEEP_EVENTS = 60
  WINDOW = 24.hours
  WINDOW_MARGIN = 15.minutes
  USERNAME = /\A[a-z0-9._]{1,30}\z/

  belongs_to :inbox
  belongs_to :conversation, optional: true
  belongs_to :contact, optional: true

  validates :username, presence: true, format: { with: USERNAME }, uniqueness: { scope: :inbox_id }
  validates :status, inclusion: { in: STATUSES }
  validates :origin, inclusion: { in: ORIGINS }

  before_validation { self.username = self.class.normalize(username) }

  scope :with_status, ->(list) { where(status: list) }

  def self.normalize(raw)
    raw.to_s.strip.sub(%r{\Ahttps?://(www\.)?instagram\.com/}i, '').delete_prefix('@').split(%r{[/?#\s]}).first.to_s.downcase
  end

  def add_event(type, text)
    list = Array(events) + [{ 'at' => Time.current.iso8601, 'type' => type, 'text' => text.to_s.first(300) }]
    self.events = list.last(KEEP_EVENTS)
  end

  def add_event!(type, text)
    add_event(type, text)
    save!
  end

  def window_closes_at
    last_incoming_at && (last_incoming_at + WINDOW)
  end

  def window_open?(at = Time.current)
    last_incoming_at.present? && at < last_incoming_at + WINDOW - WINDOW_MARGIN
  end

  def first_name
    display_name.to_s.strip.split(/\s+/).first.to_s.gsub(/[^\p{L}'-]/, '').presence
  end
end
