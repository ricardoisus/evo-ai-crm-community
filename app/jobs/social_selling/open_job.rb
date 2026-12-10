# "Enviar agora" pela tela quando a abertura vai pelo navegador do homelab: o envio leva 30-120 s, então roda aqui,
# com o lease da caixa (nunca junto de um passo do ciclo). Lease ocupado -> tenta de novo em 1 min (até 10 vezes).
# Só envia se o contato ainda está apto (pode ter sido pulado ou triado de novo enquanto esperava a vez).
class SocialSelling::OpenJob < ApplicationJob
  queue_as :default
  MAX_ATTEMPTS = 10
  SENDABLE = %w[triado sem_janela erro abordagem_manual].freeze

  def perform(prospect_id, attempt = 1)
    prospect = SocialSellingProspect.find_by(id: prospect_id)
    return unless prospect && prospect.approached_at.nil? && SENDABLE.include?(prospect.status)

    setting = SocialSellingSetting.find_by(inbox_id: prospect.inbox_id)
    return unless setting

    unless setting.acquire_lease!(SocialSelling::Cycle::BROWSER_LEASE)
      self.class.set(wait: 1.minute).perform_later(prospect_id, attempt + 1) if attempt < MAX_ATTEMPTS
      return
    end

    begin
      cycle = SocialSelling::Cycle.new(setting)
      cycle.lease_held = true
      cycle.open!(prospect, manual: true)
    ensure
      setting.release_lease!
    end
  end
end
