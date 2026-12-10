# Configurações do fluxo por automação (retomadas, resposta inválida, pedido de atendente, novo clique) e o estado
# que a sessão precisa para elas: dados do cadastro vindos do Typebot, tipo da pergunta atual e contadores.
# Tudo vazio por padrão: automações existentes seguem como antes.
class AddFlowSettingsToAutomations < ActiveRecord::Migration[7.1]
  def change
    add_column :automations, :settings, :jsonb, default: {}, null: false

    add_column :automation_sessions, :data, :jsonb, default: {}, null: false
    add_column :automation_sessions, :input_kind, :string
    add_column :automation_sessions, :prompt, :text
    add_column :automation_sessions, :notice, :string
    add_column :automation_sessions, :invalid_count, :integer, default: 0, null: false
    add_column :automation_sessions, :reminders_sent, :integer, default: 0, null: false
    add_column :automation_sessions, :last_inbound_at, :datetime
  end
end
