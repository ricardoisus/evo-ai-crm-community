# Estado do navegador do homelab (instagram-gateway) numa caixa do Social Selling, em settings.state['browser'].
#
# 423 sessao_bloqueada em qualquer rota -> pausa SÓ o que usa o navegador (aberturas, leitura de perfis e de
# seguidores); follow-ups e conversa pela API oficial seguem. Avisa por e-mail os notify_user_ids (ou os
# administradores) uma vez por bloqueio, e a tela mostra o motivo e "Entrar na conta". Volta sozinho quando o
# GET /status responder session ok (checado a cada 2 min pelo FollowerSyncJob, ou na hora pela tela).
# Homelab inacessível (suspenso 01-05 h) NÃO é bloqueio: só fica registrado.
module SocialSelling::Browser
  CHECK_EVERY = 2.minutes
  MOTIVOS = {
    'sessao_nao_confirmada' => 'sessão ainda não confirmada no navegador',
    'login_necessario' => 'o Instagram pediu login',
    'checkpoint' => 'o Instagram pediu confirmação ("confirme que é você")',
    'limite_de_acao' => 'o Instagram limitou ações da conta ("tente novamente mais tarde")',
    'conta_divergente' => 'o navegador está logado em outra conta',
    'falhas_seguidas' => '3 aberturas seguidas falharam no navegador (conferir a tela remota)'
  }.freeze

  module_function

  def usable?(setting)
    SocialSelling::Gateway.configured?(setting) && !setting.browser_paused?
  end

  # manual_resume: só volta por "Já resolvi, retomar" (POST connection/confirm), não pelo /status ok.
  def block!(setting, motivo, manual_resume: false, detail: nil)
    st = setting.state_for('browser')
    already = st['paused'] == true
    now = Time.current.iso8601
    attrs = { 'paused' => true, 'motivo' => motivo.to_s, 'paused_at' => already ? st['paused_at'] : now, 'checked_at' => now,
              'manual_resume' => manual_resume || (already && st['manual_resume'] == true), 'detail' => detail }
    attrs['session'] = 'bloqueada' unless manual_resume
    setting.write_state!('browser', st.merge(attrs))
    Rails.logger.warn("[SocialSelling] navegador pausado caixa=#{setting.inbox_id.to_s.first(8)} motivo=#{motivo}")
    notify(setting, motivo) unless already
    true
  end

  def resume!(setting, reason = 'sessão ok no navegador')
    st = setting.state_for('browser')
    return false unless st['paused']

    setting.write_state!('browser', st.merge('paused' => false, 'motivo' => nil, 'session' => 'ok', 'manual_resume' => false,
                                             'detail' => nil,
                                             'resumed_at' => Time.current.iso8601, 'resumed_reason' => reason))
    Rails.logger.info("[SocialSelling] navegador retomado caixa=#{setting.inbox_id.to_s.first(8)}")
    true
  end

  # Consulta GET /status (ou POST /session/confirm) e atualiza o estado. Sem force, só consulta quando está
  # pausado e a última checagem tem mais de CHECK_EVERY. Retorna o estado gravado.
  def check!(setting, force: false, confirm: false)
    gateway = SocialSelling::Gateway.new(setting)
    return setting.state_for('browser') unless gateway.configured?

    st = setting.state_for('browser')
    unless force || confirm
      return st unless st['paused']
      return st if st['checked_at'].present? && Time.zone.parse(st['checked_at']) > CHECK_EVERY.ago
    end

    status = confirm ? gateway.confirm_session : gateway.status
    record(setting, 'reachable' => true, 'session' => status['session'], 'account' => status['account'],
                    'busy' => status['busy'], 'motivo' => status['motivo'], 'gateway_checked_at' => status['checked_at'],
                    'last_error' => nil)
    if status['session'] == 'ok'
      resume!(setting) if confirm || setting.state_for('browser')['manual_resume'] != true
    else
      block!(setting, status['motivo'].presence || status['session'])
    end
    setting.state_for('browser')
  rescue SocialSelling::Gateway::Blocked => e
    block!(setting, e.motivo)
    setting.state_for('browser')
  rescue SocialSelling::Gateway::Busy
    record(setting, 'reachable' => true, 'busy' => true)
  rescue SocialSelling::Gateway::Error => e
    record(setting, 'reachable' => false, 'last_error' => e.code, 'last_error_at' => Time.current.iso8601)
  end

  def record(setting, attrs)
    st = setting.state_for('browser').merge(attrs).merge('checked_at' => Time.current.iso8601)
    setting.write_state!('browser', st)
  end

  def motivo_text(motivo)
    MOTIVOS[motivo.to_s] || motivo.to_s.tr('_', ' ')
  end

  def notify(setting, motivo)
    emails = User.where(id: Array(setting[:notify_user_ids])).pluck(:email).compact_blank
    AdministratorNotifications::ChannelNotificationsMailer
      .social_selling_browser_blocked(setting.inbox, motivo_text(motivo), emails.presence).deliver_later
  rescue StandardError => e
    Rails.logger.warn("[SocialSelling] aviso de bloqueio falhou #{e.class.name}")
  end
end
