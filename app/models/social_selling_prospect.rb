# Uma pessoa a abordar no Instagram pelo Social Selling (seguidor novo ou existente, lista ou cadastro manual).
class SocialSellingProspect < ApplicationRecord
  # verificando_envio: o pedido de abertura ao navegador não teve resposta (timeout); a mesma chave é repetida
  # até o gateway informar o resultado, sem risco de segunda mensagem.
  # conversa_existente: já conversa com a conta (Direct ou Evo); nunca recebe abertura (10/12/2026).
  STATUSES = %w[pendente_triagem triado nao_abordar abordagem_manual verificando_envio abordado respondeu ganho perdido
                sem_janela ia_desativada pulado erro conversa_existente].freeze
  # seguidor_existente: importação inicial da base de seguidores (10/12/2026).
  ORIGINS = %w[novo_seguidor seguidor_existente lista manual teste].freeze
  FOLLOWER_ORIGINS = %w[novo_seguidor seguidor_existente].freeze
  OPENING_CHANNELS = %w[api navegador manual].freeze
  # Agrupamento da tela (filtro "situação").
  SITUATIONS = {
    'fila' => %w[pendente_triagem triado verificando_envio],
    'manual' => %w[abordagem_manual],
    'abordados' => %w[abordado sem_janela],
    'conversando' => %w[respondeu],
    'conversa_existente' => %w[conversa_existente],
    'ganhos' => %w[ganho],
    'perdidos' => %w[nao_abordar perdido],
    'outros' => %w[pulado erro ia_desativada]
  }.freeze
  QUEUE = %w[pendente_triagem triado].freeze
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
  validates :opening_channel, inclusion: { in: OPENING_CHANNELS }, allow_nil: true

  before_validation { self.username = self.class.normalize(username) }

  scope :with_status, ->(list) { where(status: list) }

  def self.normalize(raw)
    raw.to_s.strip.sub(%r{\Ahttps?://(www\.)?instagram\.com/}i, '').delete_prefix('@').split(%r{[/?#\s]}).first.to_s.downcase
  end

  def add_event(type, text)
    list = Array(events) + [{ 'at' => Time.current.iso8601, 'type' => type, 'text' => text.to_s.first(300) }]
    self.events = list.last(KEEP_EVENTS)
  end

  # Fora do ICP ou perdido depois: motivo e data para a aba Perdidos.
  def mark_lost(reason)
    self.lost_reason = reason.to_s.first(250)
    self.lost_at = Time.current
  end

  def clear_lost
    self.lost_reason = nil
    self.lost_at = nil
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
