# Detecção de seguidores do Social Selling numa caixa (design de 10/12/2026, seção 5.2).
#
# A cada follower_sync_minutes (10): conta os seguidores pela Graph API oficial (barato, sem risco). A lista completa é
# pedida ao navegador do homelab (GET /followers) só quando a contagem mudou desde a última leitura ou passaram
# follower_full_read_hours (6), e só com a FILA VAZIA (regra de Ricardo, 10/12: ninguém pendente de triagem nem
# triado esperando abertura). "Ler seguidores agora" (force) lê na hora.
# Primeira leitura = importação completa: todos entram como seguidor_existente. Só uma leitura com complete: true
# (última página lida) conclui a importação e conta como leitura completa; uma leitura parcial (teto atingido ou
# paginação interrompida) guarda quem foi lido, registra o motivo e lê de novo depois de PARTIAL_RETRY. Depois, quem não existe ainda entra
# como novo_seguidor (pendente_triagem). exclude_usernames nunca entra.
# Estado em settings.state['follower_sync']. Homelab inacessível/suspenso: registra e tenta no próximo ciclo, sem pausar.
class SocialSelling::FollowerSync
  LOCK = 'follower_sync_until'.freeze
  LOCK_SECONDS = 15 * 60
  PARTIAL_RETRY = 1.hour

  attr_reader :setting

  def initialize(setting)
    @setting = setting
  end

  # Retorna o estado gravado (ou nil quando não era hora / outra leitura em curso).
  def call(force: false)
    return unless setting[:follower_sync_enabled] || force

    sync = setting.state_for('follower_sync')
    return if !force && sync['next_check_at'].present? && Time.zone.parse(sync['next_check_at']) > Time.current
    return unless setting.claim_slot!(LOCK, LOCK_SECONDS)

    begin
      run(sync, force)
    ensure
      setting.release_slot!(LOCK)
    end
  end

  def queue_size
    prospects.where(status: SocialSellingProspect::QUEUE, approached_at: nil).count
  end

  private

  def prospects
    SocialSellingProspect.where(inbox_id: setting.inbox_id)
  end

  def run(sync, force)
    now = Time.current
    count = SocialSelling::ProfileFetcher.new(setting).followers_count
    sync = sync.merge('last_check_at' => now.iso8601, 'next_check_at' => (now + setting[:follower_sync_minutes].to_i.minutes).iso8601,
                      'count_error' => count ? nil : 'graph_indisponivel', 'queue_size' => queue_size)
    sync['last_count'] = count if count
    sync['pending_new'] = [count - sync['known_count'].to_i, 0].max if count && sync['known_count']

    first = sync['imported_at'].blank?
    changed = count.present? && sync['last_full_read_count'] != count
    stale = sync['last_full_read_at'].blank? || Time.zone.parse(sync['last_full_read_at']) < now - setting[:follower_full_read_hours].to_f.hours
    return save(sync, 'sem_mudanca') unless force || first || changed || stale
    return save(sync, 'aguardando_releitura') if !force && sync['last_partial_read_at'].present? &&
                                                 Time.zone.parse(sync['last_partial_read_at']) > now - PARTIAL_RETRY
    return save(sync, 'aguardando_fila') if sync['queue_size'].positive? && !force
    return save(sync, 'gateway_nao_configurado') unless SocialSelling::Gateway.configured?(setting)
    return save(sync, 'navegador_pausado') if setting.browser_paused?

    read_full(sync, count, first, now)
  end

  def read_full(sync, count, first, now)
    data = SocialSelling::Gateway.new(setting).followers
    followers = Array(data['followers'])
    created = import(followers, first ? 'seguidor_existente' : 'novo_seguidor')
    sync['total_imported'] = sync['total_imported'].to_i + created
    return partial(sync, data, followers, created, now) unless data['complete'] == true

    sync.merge!('last_partial_read_at' => nil, 'partial_reason' => nil, 'partial_count' => nil)
    sync.merge!('last_full_read_at' => now.iso8601, 'last_full_read_count' => count || data['count'],
                'known_count' => data['count'] || followers.size, 'last_imported' => created, 'pending_new' => 0,
                'last_error' => nil, 'last_error_at' => nil, 'queue_size' => queue_size)
    sync['imported_at'] ||= now.iso8601
    save(sync, first ? 'importacao_inicial' : 'lido')
  rescue SocialSelling::Gateway::Blocked => e
    SocialSelling::Browser.block!(setting, e.motivo)
    save(sync, 'navegador_bloqueado')
  rescue SocialSelling::Gateway::Busy
    sync['next_check_at'] = 1.minute.from_now.iso8601 # o navegador está em outra ação: tenta daqui a 1 min
    save(sync, 'navegador_ocupado')
  rescue SocialSelling::Gateway::Error => e
    sync.merge!('last_error' => e.code, 'last_error_at' => Time.current.iso8601)
    save(sync, e.is_a?(SocialSelling::Gateway::Unavailable) ? 'homelab_indisponivel' : 'erro')
  end

  # Leitura parcial: não conclui a importação nem marca leitura completa (known_count/last_full_read_* ficam como estão).
  def partial(sync, data, followers, created, now)
    sync.merge!('last_partial_read_at' => now.iso8601, 'partial_reason' => data['motivo'].presence || 'leitura_incompleta',
                'partial_count' => followers.size, 'last_imported' => created, 'last_error' => nil, 'last_error_at' => nil,
                'queue_size' => queue_size)
    Rails.logger.warn("[SocialSelling] leitura de seguidores parcial caixa=#{setting.inbox_id.to_s.first(8)} motivo=#{sync['partial_reason']}")
    save(sync, 'leitura_parcial')
  end

  def import(followers, origin)
    excluded = setting.excluded_usernames.to_set
    names = followers.map { |f| SocialSellingProspect.normalize(f['username']) }
    existing = prospects.where(username: names).pluck(:username).to_set
    sender = SocialSelling::Sender.new(setting)
    followers.count do |f|
      username = SocialSellingProspect.normalize(f['username'])
      next false if username.blank? || excluded.include?(username) || existing.include?(username)

      existing << username
      create_prospect(sender, f, username, origin)
    end
  end

  def create_prospect(sender, follower, username, origin)
    prospect = prospects.new(username: username, origin: origin, display_name: follower['full_name'].presence,
                             is_private: follower['is_private'], followed_at: origin == 'novo_seguidor' ? Time.current : nil)
    if origin == 'novo_seguidor'
      prospect.add_event('seguiu', 'Seguiu a conta (detectado na leitura de seguidores)')
    else
      prospect.add_event('seguidor_existente', 'Já seguia a conta (importação inicial dos seguidores)')
    end
    sender.link(prospect)
    SocialSellingProspect.transaction(requires_new: true) { prospect.save! }
    SocialSelling::ExistingConversation.check!(setting, prospect, sender: sender) # já conversa: sai da fila na hora
    true
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    false
  end

  def save(sync, outcome)
    sync['last_result'] = outcome
    setting.write_state!('follower_sync', sync)
  end
end
