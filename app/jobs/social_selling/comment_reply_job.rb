# Resposta privada (com o botão do diagnóstico) e pública a um comentário "venda/vendas" (SocialSelling::CommentTrigger).
# Sem novas tentativas automáticas: resultado incerto pode ter chegado e a Meta só aceita uma resposta privada.
class SocialSelling::CommentReplyJob < ApplicationJob
  queue_as :default

  def perform(event_id)
    SocialSelling::CommentTrigger.reply!(event_id)
  end
end
