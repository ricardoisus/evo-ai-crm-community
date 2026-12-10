# Ritmo humano das respostas do agente nativo por canal (AgentBots::ReplyPacing): tempo de digitação antes de cada
# mensagem, indicador "digitando" (Instagram) e resposta quebrada em mais de uma mensagem. {} = desligado (como antes).
class AddReplyPacingToAgentBotInboxes < ActiveRecord::Migration[7.1]
  def change
    add_column :agent_bot_inboxes, :reply_pacing, :jsonb, default: {}, null: false
  end
end
