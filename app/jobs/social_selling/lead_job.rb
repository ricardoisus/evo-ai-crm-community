# Passos do cadastro do lead do Social Selling (SocialSelling::LeadHandoff): 'deliver' (com e-mail ou no fim da espera de
# 5 min), 'retry' (falha de rede antes de chegar ao n8n) e 'update_email' (e-mail que chegou depois do envio).
class SocialSelling::LeadJob < ApplicationJob
  queue_as :high

  def perform(conversation_id, action)
    conversation = Conversation.find_by(id: conversation_id)
    return unless conversation

    handoff = SocialSelling::LeadHandoff.new(conversation)
    case action.to_s
    when 'deliver', 'retry' then handoff.deliver!(action.to_s)
    when 'update_email' then handoff.update_email!
    end
  end
end
