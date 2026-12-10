# Comentário "venda/vendas" no Instagram -> resposta privada com botão -> diagnóstico pelo Direct (Incon, 10/12/2026).
# Uma linha por comentário recebido que casou a palavra-chave (idempotência por comentário) e o que foi feito com ele.
class CreateSocialSellingCommentEvents < ActiveRecord::Migration[7.1]
  def change
    create_table :social_selling_comment_events, id: :uuid do |t|
      t.uuid :inbox_id, null: false
      t.string :comment_id, null: false
      t.string :igsid, null: false # quem comentou (id do Instagram no escopo do app)
      t.string :username
      t.string :media_id
      t.string :ad_id
      t.string :parent_id
      t.text :text
      t.datetime :commented_at
      # recebido | enviando | enviado | falhou | incerto | ignorado | iniciado (tocou no botão)
      t.string :status, null: false, default: 'recebido'
      t.string :reason
      t.text :private_reply_text
      t.string :private_reply_message_id
      t.datetime :private_reply_at
      t.string :public_reply_state
      t.string :public_reply_text
      t.uuid :conversation_id
      t.datetime :started_at
      t.timestamps
    end
    add_index :social_selling_comment_events, %i[inbox_id comment_id], unique: true
    add_index :social_selling_comment_events, %i[inbox_id igsid]
  end
end
