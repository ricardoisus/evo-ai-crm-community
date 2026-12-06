class CreateAutomations < ActiveRecord::Migration[7.1]
  def change
    create_table :automations, id: :uuid do |t|
      t.string :name, null: false
      t.string :client
      t.references :inbox, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.jsonb :trigger, null: false, default: {}
      t.integer :priority, null: false, default: 100
      t.string :typebot_public_id
      t.jsonb :actions, null: false, default: {}
      t.integer :wait_seconds, null: false, default: 600
      t.integer :expiry_seconds, null: false, default: 86_400
      t.boolean :ai_handoff, null: false, default: false
      t.jsonb :test_numbers, null: false, default: []
      t.string :status, null: false, default: 'draft'
      t.datetime :activated_at
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :automations, [:inbox_id, :status, :priority]

    create_table :automation_sessions, id: :uuid do |t|
      t.references :conversation, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :automation, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :entry_message, type: :uuid, foreign_key: { to_table: :messages, on_delete: :nullify }
      t.string :state, null: false
      t.string :typebot_session_id
      t.string :token, null: false
      t.jsonb :options, null: false, default: []
      t.jsonb :answers, null: false, default: []
      t.string :result
      t.datetime :typed_at
      t.string :provider_id
      t.datetime :expires_at, null: false
      t.timestamps
    end
    add_index :automation_sessions, :conversation_id, unique: true,
              where: "state IN ('pending','inflight','waiting')", name: 'index_automation_sessions_one_open_per_conversation'
    add_index :automation_sessions, [:state, :expires_at]
  end
end
