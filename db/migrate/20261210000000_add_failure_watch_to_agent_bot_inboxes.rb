# Vigia de falhas: a configuração passa a morar no vínculo canal↔agente (agent_bot_inboxes.failure_watch).
# Motivo: o evo-ai-core-service reescreve agent_bots.bot_config inteiro sempre que o agente é editado
# (modelo, prompt, ferramentas) e apagava a chave failure_watch, desligando o vigia em silêncio.
# A cópia abaixo leva a configuração atual de cada agente para os seus vínculos ativos.
class AddFailureWatchToAgentBotInboxes < ActiveRecord::Migration[7.1]
  def up
    add_column :agent_bot_inboxes, :failure_watch, :jsonb, default: {}, null: false
    execute <<~SQL.squish
      UPDATE agent_bot_inboxes abi
         SET failure_watch = ab.bot_config -> 'failure_watch'
        FROM agent_bots ab
       WHERE ab.id = abi.agent_bot_id
         AND jsonb_typeof(ab.bot_config -> 'failure_watch') = 'object'
    SQL
  end

  def down
    remove_column :agent_bot_inboxes, :failure_watch
  end
end
