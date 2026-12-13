# Social Selling: quando chega a PRIMEIRA resposta de alguém que recebeu a abertura pelo navegador do homelab e a
# Meta não mandou o eco dessa mensagem, a abertura registrada no prospect entra na conversa antes de o agente de IA
# processar a resposta (roda no SyncDispatcher, antes do AgentBotListener). Com eco, só liga o prospect à conversa.
class SocialSellingListener < BaseListener
  def message_created(event)
    message = extract_message_and_account(event)[0]
    return unless message&.incoming?

    # Resposta "venda/vendas" a um Story: entra em modo diagnóstico antes de o agente processar (desligado por padrão).
    SocialSelling::StoryTrigger.observe(message)

    prospect = waiting_prospect(message)
    return unless prospect

    setting = SocialSellingSetting.find_by(inbox_id: message.inbox_id)
    return unless setting

    SocialSelling::Sender.new(setting).link(prospect)
    prospect.save! if prospect.changed?
  rescue StandardError => e
    Rails.logger.error("[SocialSelling] listener falhou #{e.class.name}")
  end

  private

  def waiting_prospect(message)
    username = message.conversation&.contact&.additional_attributes.to_h['social_instagram_user_name'].to_s.downcase
    return if username.blank?

    SocialSellingProspect.where(inbox_id: message.inbox_id, username: username, opening_channel: 'navegador', opening_injected_at: nil)
                         .where.not(approached_at: nil).first
  end
end
