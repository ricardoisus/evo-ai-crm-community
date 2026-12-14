# Configuração do Social Selling de uma caixa do Instagram (uma linha por caixa).
# Tudo o que o ciclo faz é configurável aqui e aparece na tela /social-selling.
class SocialSellingSetting < ApplicationRecord
  TIMEZONE = 'America/Sao_Paulo'.freeze
  DEFAULTS = {
    'auto_approach' => true,
    'hours_start' => 8,
    'hours_end' => 21,
    'max_openings_per_day' => 30, # 15 -> 30 em 10/12/2026 (Ricardo), junto da abertura pelo navegador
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
    # Seguidores e navegador do homelab (instagram-gateway): endereço e token só no servidor, em env
    # SOCIAL_SELLING_GATEWAY_URL (origem https) e SOCIAL_SELLING_GATEWAY_TOKEN (ver SocialSelling::Gateway).
    # Um 'gateway_url' antigo gravado na config é ignorado.
    # Tela remota do navegador (noVNC atrás do Cloudflare Access) aberta pelo botão "Entrar na conta".
    'remote_login_url' => nil,
    'follower_sync_enabled' => false,
    'follower_sync_minutes' => 10,
    'follower_full_read_hours' => 6,
    'exclude_usernames' => [],
    'browser_openings_per_day' => 30,
    # Conversas existentes no Direct (SocialSelling::DirectSync): quem já conversa nunca recebe abertura.
    'direct_sync_enabled' => true,
    'direct_sync_hours' => 6,
    # Histórico do Direct antes do agente responder à primeira mensagem (SocialSelling::HistoryImport).
    'history_import_enabled' => true,
    # Cadastro do lead pelo agente (SocialSelling::LeadHandoff): contas de teste cujo lead vai ao n8n com teste: true
    # (o n8n devolve o que faria e não envia nada à Clint/SDR).
    'lead_test_usernames' => [],
    # Comentário "venda/vendas" -> resposta privada com botão -> diagnóstico pelo Direct (SocialSelling::CommentTrigger,
    # aprovado por Ricardo em 10/12/2026). DESLIGADO por padrão.
    'comment_trigger_enabled' => false,
    # Resposta "venda/vendas" a um Story/anúncio no Story -> mesmo diagnóstico (SocialSelling::StoryTrigger). DESLIGADO por padrão.
    # Usa as mesmas palavras (comment_keywords) e a mesma lista de teste (comment_only_usernames) do comentário.
    'story_trigger_enabled' => false,
    # Lista de permissão para testar o gatilho: com contas aqui, só os comentários delas são respondidos. Vazia = todos.
    'comment_only_usernames' => [],
    'comment_keywords' => %w[venda vendas],
    'comment_public_reply_enabled' => true,
    'comment_public_replies' => ['Te chamei no Direct! 💬', 'Acabei de te mandar uma mensagem no Direct 😉',
                                 'Olha seu Direct, já te chamei por lá!'],
    'comment_private_reply' => "Oi{nome}! Vi seu comentário 😊\n\nPara liberar seu diagnóstico gratuito, vou te fazer " \
                               'algumas perguntas rápidas.',
    # Botões do Instagram aceitam no máximo 20 caracteres ("Liberar meu diagnóstico" tem 23).
    'comment_button_title' => 'Liberar diagnóstico',
    'diagnostic_reminder_hours' => 2,
    'diagnostic_reminder_text' => 'Ficou faltando pouco para liberar seu diagnóstico 🙂',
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
                pipeline_id stage_ids notify_user_ids follower_sync_enabled follower_sync_minutes
                follower_full_read_hours exclude_usernames browser_openings_per_day remote_login_url
                direct_sync_enabled direct_sync_hours history_import_enabled lead_test_usernames
                comment_trigger_enabled story_trigger_enabled comment_only_usernames comment_keywords comment_public_reply_enabled comment_public_replies
                comment_private_reply comment_button_title diagnostic_reminder_hours diagnostic_reminder_text].freeze
  COUNTER_KEYS = %w[day openings followups browser_openings browser_followups consecutive_errors].freeze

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

  # Contadores do dia (aberturas, follow-ups, aberturas pelo navegador). Os demais blocos de `state`
  # (follower_sync, browser, travas) são gravados por chave, sem sobrescrever o resto (jobs paralelos).
  def counters
    s = state || {}
    return s.slice(*COUNTER_KEYS) if s['day'] == today_key

    { 'day' => today_key, 'openings' => 0, 'followups' => 0, 'browser_openings' => 0, 'browser_followups' => 0,
      'consecutive_errors' => s['consecutive_errors'].to_i }
  end

  def bump!(kind, ok)
    c = counters
    if ok
      c[kind] = c[kind].to_i + 1
      c['consecutive_errors'] = 0
    else
      c['consecutive_errors'] = c['consecutive_errors'].to_i + 1
    end
    self.class.where(id: id).update_all(["state = COALESCE(state, '{}'::jsonb) || ?::jsonb, updated_at = ?", c.to_json, Time.current])
    reload_state
    c
  end

  # Grava um bloco de `state` (ex.: follower_sync, browser) sem tocar nos outros.
  def write_state!(key, value)
    self.class.where(id: id).update_all(["state = jsonb_set(COALESCE(state, '{}'::jsonb), ?::text[], ?::jsonb, true)",
                                         "{#{key}}", value.to_json])
    reload_state
    value
  end

  def state_for(key)
    (state || {})[key.to_s] || {}
  end

  # Trava atômica por tempo em `state[key]` (ISO8601). true = esta chamada ficou com a vaga até now + seconds.
  # Usada para 1 leitura de perfil pelo navegador por minuto e para não sobrepor leituras de seguidores.
  def claim_slot!(key, seconds)
    now = Time.current
    claimed = self.class.where(id: id)
                  .where('state->>? IS NULL OR (state->>?)::timestamptz < ?', key.to_s, key.to_s, now)
                  .update_all(["state = jsonb_set(COALESCE(state, '{}'::jsonb), ?::text[], to_jsonb(?::text), true)",
                               "{#{key}}", (now + seconds).iso8601(3)]) == 1
    reload_state
    claimed
  end

  def release_slot!(key)
    self.class.where(id: id).update_all(["state = COALESCE(state, '{}'::jsonb) - ?", key.to_s])
    reload_state
  end

  # ---------- navegador do homelab ----------
  def browser_paused?
    state_for('browser')['paused'] == true
  end

  def browser_openings_left
    cfg['browser_openings_per_day'].to_i - counters['browser_openings'].to_i
  end

  def comment_only_usernames
    Array(cfg['comment_only_usernames']).map { |u| SocialSellingProspect.normalize(u) }.compact_blank
  end

  def excluded_usernames
    Array(cfg['exclude_usernames']).map { |u| SocialSellingProspect.normalize(u) }.compact_blank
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

  # Envio pelo navegador leva até 3 min: estende o lease do passo em curso para outro não começar no meio.
  def extend_lease!(seconds)
    update_columns(running_until: Time.current + seconds)
  end

  def reload_state
    self.state = self.class.where(id: id).pick(:state) || {}
    clear_attribute_change(:state)
  end

  private

  def validate_config
    c = cfg
    errors.add(:config, 'horário inválido') unless c['hours_start'].to_i.between?(0, 23) && c['hours_end'].to_i.between?(1, 24) &&
                                                   c['hours_start'].to_i < c['hours_end'].to_i
    errors.add(:config, 'limites inválidos') unless c['max_openings_per_day'].to_i.between?(0, 200) &&
                                                    c['max_followups_per_day'].to_i.between?(0, 400) &&
                                                    c['max_followups'].to_i.between?(0, 3)
    errors.add(:config, 'limite de aberturas pelo navegador inválido') unless c['browser_openings_per_day'].to_i.between?(0, 60)
    errors.add(:config, 'intervalo da leitura de seguidores inválido') unless c['follower_sync_minutes'].to_i.between?(5, 1440)
    errors.add(:config, 'intervalo da leitura das conversas do Direct inválido') unless c['direct_sync_hours'].to_f.between?(1, 72)
    errors.add(:config, 'intervalo da leitura completa inválido') unless c['follower_full_read_hours'].to_f.between?(1, 168)
    errors.add(:config, 'endereço da tela remota inválido (use https://)') if c['remote_login_url'].present? &&
                                                                           !c['remote_login_url'].to_s.match?(%r{\Ahttps://[^\s/?#]+[^\s]*\z}i)
    errors.add(:config, 'contas de teste do lead inválidas') unless c['lead_test_usernames'].is_a?(Array) && c['lead_test_usernames'].size <= 20
    errors.add(:config, 'contas excluídas inválidas') unless c['exclude_usernames'].is_a?(Array) && c['exclude_usernames'].size <= 100
    errors.add(:config, 'espera do follow-up inválida') unless c['followup_after_hours'].to_f.between?(1, 23)
    %w[opening_interval_min followup_interval_min].each do |k|
      a, b = Array(c[k]).map(&:to_f)
      errors.add(:config, "#{k} inválido") unless a && b && a.positive? && b >= a && b <= 120
    end
    validate_comment_config(c)
    c['followup_messages'].each_value do |text|
      errors.add(:config, 'texto de follow-up vazio ou longo demais') if text.to_s.strip.empty? || text.to_s.length > 600
    end
  end

  def validate_comment_config(c)
    errors.add(:config, 'gatilho do Story inválido') unless [true, false].include?(c['story_trigger_enabled'])
    keywords = c['comment_keywords']
    errors.add(:config, 'palavras do comentário inválidas') unless keywords.is_a?(Array) && keywords.size.between?(1, 20) &&
                                                                  keywords.all? { |k| k.to_s.strip.length.between?(2, 40) }
    errors.add(:config, 'contas de teste do comentário inválidas') unless c['comment_only_usernames'].is_a?(Array) &&
                                                                          c['comment_only_usernames'].size <= 20
    replies = c['comment_public_replies']
    errors.add(:config, 'respostas públicas inválidas') unless replies.is_a?(Array) && replies.size <= 10 &&
                                                              replies.all? { |r| r.to_s.strip.length.between?(1, 300) }
    errors.add(:config, 'liste ao menos uma resposta pública') if c['comment_public_reply_enabled'] == true && replies.blank?
    errors.add(:config, 'resposta privada vazia ou longa demais') unless c['comment_private_reply'].to_s.strip.length.between?(1, 900)
    errors.add(:config, 'texto do botão deve ter de 1 a 20 caracteres') unless c['comment_button_title'].to_s.strip.length.between?(1, 20)
    errors.add(:config, 'espera do lembrete inválida') unless c['diagnostic_reminder_hours'].to_f.between?(0.5, 23)
    errors.add(:config, 'lembrete vazio ou longo demais') unless c['diagnostic_reminder_text'].to_s.strip.length.between?(1, 600)
  end
end
