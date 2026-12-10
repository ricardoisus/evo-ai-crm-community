# "Ler conversas do Direct" (botão na tela / implantação): lê na hora a lista de conversas existentes no Direct de uma
# caixa (SocialSelling::DirectSync) e tira da fila quem já conversa. O ciclo normal roda em FollowerSyncJob.
class SocialSelling::DirectSyncJob < ApplicationJob
  queue_as :default

  def perform(inbox_id)
    setting = SocialSellingSetting.find_by(inbox_id: inbox_id)
    return unless setting

    SocialSelling::DirectSync.new(setting).call(force: true)
  end
end
