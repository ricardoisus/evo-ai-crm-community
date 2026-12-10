# Social Selling do Instagram (Incon, 10/12/2026): abordagem de novos seguidores/listas, follow-ups e desfecho,
# tudo no CRM e visível na tela /social-selling. Substitui o ciclo que rodava no Mac (ciclo.py + launchd).
class CreateSocialSelling < ActiveRecord::Migration[7.1]
  def change
    create_table :social_selling_settings, id: :uuid do |t|
      t.uuid :inbox_id, null: false
      t.boolean :enabled, null: false, default: false
      t.string :paused_reason
      t.jsonb :config, null: false, default: {}
      t.jsonb :state, null: false, default: {}
      t.datetime :next_send_at
      t.datetime :last_run_at
      t.jsonb :last_run_result
      t.datetime :running_until
      t.timestamps
    end
    add_index :social_selling_settings, :inbox_id, unique: true

    create_table :social_selling_prospects, id: :uuid do |t|
      t.uuid :inbox_id, null: false
      t.string :username, null: false
      t.string :display_name
      t.string :origin, null: false, default: 'novo_seguidor'
      t.string :status, null: false, default: 'pendente_triagem'
      t.string :decision
      t.string :decision_reason
      t.boolean :force_approach, null: false, default: false
      t.jsonb :dossier
      t.text :profile_notes
      t.text :opening_message
      t.uuid :contact_id
      t.uuid :conversation_id
      t.uuid :last_message_id
      t.integer :followups_sent, null: false, default: 0
      t.datetime :approached_at
      t.datetime :last_outgoing_at
      t.datetime :last_incoming_at
      t.datetime :outcome_checked_at
      t.string :outcome
      t.string :pipeline_stage
      t.uuid :pipeline_item_id
      t.string :error_code
      t.jsonb :events, null: false, default: []
      t.uuid :created_by_id
      t.timestamps
    end
    add_index :social_selling_prospects, %i[inbox_id username], unique: true
    add_index :social_selling_prospects, %i[inbox_id status]
    add_index :social_selling_prospects, :conversation_id
  end
end
