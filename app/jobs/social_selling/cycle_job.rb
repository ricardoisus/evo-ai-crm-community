# A cada minuto: um passo do Social Selling em cada caixa ligada (SocialSelling::Cycle). O próprio passo respeita
# horário, intervalo entre envios e limites; triagem e sincronização rodam mesmo fora do horário.
class SocialSelling::CycleJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform
    SocialSellingSetting.where(enabled: true, paused_reason: nil).find_each do |setting|
      SocialSelling::Cycle.new(setting).step
    rescue StandardError => e
      Rails.logger.error("[SocialSelling] caixa=#{setting.inbox_id.to_s.first(8)} erro=#{e.class.name}: #{e.message.first(200)}")
    end
  end
end
