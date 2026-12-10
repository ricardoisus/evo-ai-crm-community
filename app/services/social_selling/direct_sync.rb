# Lista de conversas que já existem no Direct do Instagram de uma caixa (Ricardo, 10/12/2026).
#
# A cada direct_sync_hours (6) — e na hora por "Ler conversas do Direct" / force — pede ao navegador do homelab a lista
# de conversas (GET /threads do instagram-gateway: rola a caixa de entrada e lê as solicitações, sem abrir conversa
# nenhuma) e guarda em social_selling_direct_threads (username, thread_key, pasta). Em seguida tira da fila quem já tem
# conversa (SocialSelling::ExistingConversation.sweep!).
# Uma lista parcial (teto, paginação interrompida) também é gravada: quem aparece nela tem conversa; a ausência não
# prova nada, então não apaga ninguém, e uma nova leitura é tentada em PARTIAL_RETRY.
# Aberturas pelo navegador esperam a primeira leitura completa (fresh?): sem ela, não dá para saber quem já conversa.
# Estado em settings.state['direct_sync']. Homelab fora/ocupado: tenta de novo depois, sem pausar nada.
class SocialSelling::DirectSync
  LOCK = 'direct_sync_until'.freeze
  LOCK_SECONDS = 15 * 60
  PARTIAL_RETRY = 1.hour
  BUSY_RETRY = 2.minutes
  ERROR_RETRY = 10.minutes
  FRESH_FOR = 24.hours
  MAX_THREADS = 2000

  attr_reader :setting

  def initialize(setting)
    @setting = setting
  end

  # A última leitura completa tem menos de FRESH_FOR.
  def self.fresh?(setting)
    at = setting.state_for('direct_sync')['last_complete_at']
    at.present? && Time.zone.parse(at) > FRESH_FOR.ago
  end

  def call(force: false)
    return unless setting[:direct_sync_enabled] || force
    return unless SocialSelling::Gateway.configured?(setting)

    st = setting.state_for('direct_sync')
    return if !force && st['next_at'].present? && Time.zone.parse(st['next_at']) > Time.current
    return save(st, 'navegador_pausado', ERROR_RETRY) if setting.browser_paused?
    return unless setting.claim_slot!(LOCK, LOCK_SECONDS)

    begin
      read(st)
    ensure
      setting.release_slot!(LOCK)
    end
  end

  private

  def read(st)
    now = Time.current
    data = SocialSelling::Gateway.new(setting).threads(max: MAX_THREADS)
    threads = Array(data['threads']).reject { |t| t['is_group'] }
    store(threads, now)
    marked = SocialSelling::ExistingConversation.sweep!(setting)
    complete = data['complete'] == true
    st = st.merge('last_read_at' => now.iso8601, 'count' => threads.size, 'complete' => complete,
                  'motivo' => complete ? nil : data['motivo'].presence || 'leitura_incompleta', 'marked' => marked,
                  'total_known' => SocialSellingDirectThread.where(inbox_id: setting.inbox_id).count,
                  'last_error' => nil, 'last_error_at' => nil)
    st['last_complete_at'] = now.iso8601 if complete
    Rails.logger.info("[SocialSelling] conversas do Direct caixa=#{setting.inbox_id.to_s.first(8)} lidas=#{threads.size} " \
                      "completa=#{complete} marcados=#{marked}")
    save(st, complete ? 'lido' : 'leitura_parcial', complete ? setting[:direct_sync_hours].to_f.hours : PARTIAL_RETRY)
  rescue SocialSelling::Gateway::Blocked => e
    SocialSelling::Browser.block!(setting, e.motivo)
    save(st, 'navegador_bloqueado', ERROR_RETRY)
  rescue SocialSelling::Gateway::Busy
    save(st, 'navegador_ocupado', BUSY_RETRY)
  rescue SocialSelling::Gateway::Error => e
    save(st.merge('last_error' => e.code, 'last_error_at' => Time.current.iso8601),
         e.is_a?(SocialSelling::Gateway::Unavailable) ? 'homelab_indisponivel' : 'erro', ERROR_RETRY)
  end

  def store(threads, now)
    rows = threads.filter_map do |t|
      username = SocialSellingProspect.normalize(t['username'])
      next if username.blank?

      { inbox_id: setting.inbox_id, username: username, full_name: t['full_name'].to_s.first(200).presence,
        thread_key: t['thread_key'].to_s.presence, folder: t['folder'].to_s.presence,
        last_activity_at: (Time.zone.parse(t['last_activity_at']) rescue nil), seen_at: now, created_at: now, updated_at: now }
    end.uniq { |r| r[:username] }
    return if rows.empty?

    SocialSellingDirectThread.upsert_all(rows, unique_by: %i[inbox_id username],
                                               update_only: %i[full_name thread_key folder last_activity_at seen_at])
  end

  def save(st, outcome, wait)
    setting.write_state!('direct_sync', st.merge('last_result' => outcome, 'next_at' => (Time.current + wait).iso8601))
  end
end
