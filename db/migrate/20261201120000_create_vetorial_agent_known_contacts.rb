class CreateVetorialAgentKnownContacts < ActiveRecord::Migration[7.1]
  def change
    create_table :vetorial_agent_known_contacts, id: :uuid, default: -> { 'gen_random_uuid()' } do |t|
      t.uuid :deployment_id, null: false
      t.string :phone_key, null: false
      t.datetime :created_at, null: false
    end
    add_index :vetorial_agent_known_contacts, %i[deployment_id phone_key], unique: true, name: 'vetorial_known_contact_phone'
    add_foreign_key :vetorial_agent_known_contacts, :vetorial_agent_deployments, column: :deployment_id
  end
end
