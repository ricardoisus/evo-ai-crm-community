# Social Selling (Incon, 10/12/2026): conversas que já existem no Direct do Instagram (lidas pelo navegador do homelab,
# GET /threads do instagram-gateway), guardadas por caixa. Quem já tem conversa nunca recebe "primeira mensagem";
# thread_key permite abrir a conversa certa para importar o histórico.
class CreateSocialSellingDirectThreads < ActiveRecord::Migration[7.1]
  def change
    create_table :social_selling_direct_threads, id: :uuid do |t|
      t.uuid :inbox_id, null: false
      t.string :username, null: false
      t.string :full_name
      t.string :thread_key
      t.string :folder # INBOX | PENDING (solicitação)
      t.datetime :last_activity_at
      t.datetime :seen_at, null: false # última leitura da lista em que a conversa apareceu
      t.timestamps
    end
    add_index :social_selling_direct_threads, %i[inbox_id username], unique: true
  end
end
