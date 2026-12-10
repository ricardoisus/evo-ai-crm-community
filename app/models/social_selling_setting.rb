# Configuração do Social Selling de uma caixa do Instagram (uma linha por caixa).
# Tudo o que o ciclo faz é configurável aqui e aparece na tela /social-selling.
class SocialSellingSetting < ApplicationRecord
  TIMEZONE = 'America/Sao_Paulo'.freeze
  DEFAULTS = {
    'auto_approach' => true,
    'hours_start' => 8,
    'hours_end' => 21,
    'max_openings_per_day' => 15,
    'max_followups_per_day' => 30,
    'followup_after_hours' => 18,
    'max_followups' => 3,
    'opening_interval_min' => [3, 8],
    'followup_interval_min' => [5, 10],
    'ig_business_id' => nil,
    'model' => 'gpt-5.4-mini',
    'pipeline_id' => nil,
    'stage_ids' => {},
    'notify_user_ids' => [],
    'sender_user_id' => nil,
    'followup_messages' => {
      '1' => "Retomando por aqui{nome}.\n\nEu pergunto porque a Incon ajuda marcas a atrair e ativar revendedoras em consignação.\n\n" \
             'Hoje você trabalha com revendedoras?',
      '2' => "Um padrão que vemos bastante: a marca recebe muita candidata, mas poucas viram revendedora ativa.\n\n" \
             'Isso acontece por aí também?',
      '3' => "Última mensagem por aqui, para não te incomodar.\n\nSe fizer sentido ver como isso funcionaria na sua marca, " \
             "me passa seu WhatsApp com DDD que um gerente de contas do nosso time te chama.\n\nSe agora não for prioridade, tudo bem!"
    }
  }.freeze
  EDITABLE = %w[auto_approach hours_start hours_end max_openings_per_day max_followups_per_day followup_after_hours
                max_followups opening_interval_min followup_interval_min followup_messages ig_business_id model
                pipeline_id stage_ids notify_user_ids].freeze

  belongs_to :inbox

  validates :inbox_id, uniqueness: true
  validate :validate_config

  def cfg
    DEFAULTS.merge(config || {}) { |key, default, value| key == 'followup_messages' ? default.merge(value || {}) : value }
  end

  def [](key)
    cfg[key.to_s]
  end

  def zone
    ActiveSupport::TimeZone[TIMEZONE]
  end

  def in_business_hours?(at = Time.current)
    local = at.in_time_zone(zone)
    local.hour >= cfg['hours_start'].to_i && local.hour < cfg['hours_end'].to_i
  end

  # Próximo instante dentro do horário comercial (o próprio instante, se já estiver dentro).
  def business_time(at)
    local = at.in_time_zone(zone)
    start = cfg['hours_start'].to_i
    return local.change(hour: start) if local.hour < start
    return (local + 1.day).change(hour: start) if local.hour >= cfg['hours_end'].to_i

    local
  end

  def today_key
    Time.current.in_time_zone(zone).to_date.iso8601
  end

  def counters
    s = state || {}
    s['day'] == today_key ? s : { 'day' => today_key, 'openings' => 0, 'followups' => 0, 'consecutive_errors' => s['consecutive_errors'].to_i }
  end

  def bump!(kind, ok)
    c = counters
    if ok
      c[kind] = c[kind].to_i + 1
      c['consecutive_errors'] = 0
    else
      c['consecutive_errors'] = c['consecutive_errors'].to_i + 1
    end
    update_columns(state: c, updated_at: Time.current)
    c
  end

  def random_interval(kind)
    min, max = Array(cfg["#{kind}_interval_min"]).map(&:to_f)
    rand((min || 3) * 60..(max || min || 8) * 60).seconds
  end

  def agent_bot_inbox
    inbox.agent_bot_inbox
  end

  def agent_bot
    agent_bot_inbox&.agent_bot
  end

  # Lease simples para o ciclo não rodar em paralelo (job do Sidekiq + botão "rodar agora").
  def acquire_lease!(seconds = 120)
    now = Time.current
    self.class.where(id: id).where('running_until IS NULL OR running_until < ?', now)
        .update_all(running_until: now + seconds) == 1
  end

  def release_lease!
    update_columns(running_until: nil)
  end

  private

  def validate_config
    c = cfg
    errors.add(:config, 'horário inválido') unless c['hours_start'].to_i.between?(0, 23) && c['hours_end'].to_i.between?(1, 24) &&
                                                   c['hours_start'].to_i < c['hours_end'].to_i
    errors.add(:config, 'limites inválidos') unless c['max_openings_per_day'].to_i.between?(0, 200) &&
                                                    c['max_followups_per_day'].to_i.between?(0, 400) &&
                                                    c['max_followups'].to_i.between?(0, 3)
    errors.add(:config, 'espera do follow-up inválida') unless c['followup_after_hours'].to_f.between?(1, 23)
    %w[opening_interval_min followup_interval_min].each do |k|
      a, b = Array(c[k]).map(&:to_f)
      errors.add(:config, "#{k} inválido") unless a && b && a.positive? && b >= a && b <= 120
    end
    c['followup_messages'].each_value do |text|
      errors.add(:config, 'texto de follow-up vazio ou longo demais') if text.to_s.strip.empty? || text.to_s.length > 600
    end
  end
end
