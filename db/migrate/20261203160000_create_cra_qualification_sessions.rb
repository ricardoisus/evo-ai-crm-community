class CreateCraQualificationSessions < ActiveRecord::Migration[7.1]
  def change
    create_table :cra_qualification_sessions, id: :uuid do |t|
      t.references :conversation, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.references :entry_message, type: :uuid, foreign_key: { to_table: :messages, on_delete: :nullify }
      t.string :state, null: false
      t.string :step, null: false
      t.string :token, null: false
      t.string :provider_id
      t.boolean :qualified, null: false, default: false
      t.datetime :expires_at, null: false
      t.timestamps
    end
    add_index :cra_qualification_sessions, [:state, :expires_at]
  end
end
