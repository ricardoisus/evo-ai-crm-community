# A cada minuto: detecção de seguidores do Social Selling em cada caixa ligada (SocialSelling::FollowerSync). Cada
# caixa só roda de fato a cada follower_sync_minutes. Também confere a sessão do navegador do homelab quando ela está
# pausada por bloqueio (volta sozinha quando o /status responde ok). force (botão "Ler seguidores agora") lê a lista
# completa na hora, sem esperar o intervalo nem a fila esvaziar. Também lê a lista de conversas do Direct
# (SocialSelling::DirectSync, a cada direct_sync_hours), para quem já conversa nunca receber abertura.
class SocialSelling::FollowerSyncJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform(inbox_id = nil, force = false)
    scope = SocialSellingSetting.where(enabled: true)
    scope = SocialSellingSetting.where(inbox_id: inbox_id) if inbox_id
    scope.find_each do |setting|
      SocialSelling::Browser.check!(setting) if setting.browser_paused?
      next if setting.paused_reason.present? && !force

      SocialSelling::FollowerSync.new(setting).call(force: force)
      SocialSelling::DirectSync.new(setting).call unless force # conversas do Direct (a cada direct_sync_hours)
    rescue StandardError => e
      Rails.logger.error("[SocialSelling] seguidores caixa=#{setting.inbox_id.to_s.first(8)} erro=#{e.class.name}: #{e.message.first(200)}")
    end
  end
end
