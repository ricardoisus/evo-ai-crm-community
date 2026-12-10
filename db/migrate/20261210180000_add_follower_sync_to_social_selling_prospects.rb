# Social Selling: seguidores e abertura pelo navegador do homelab (Incon, 10/12/2026, fase 2 do design
# docs/superpowers/specs/2026-12-10-social-selling-seguidores-design.md). Por onde saiu a abertura, envio incerto
# para conferência, dados da lista de seguidores e o motivo/data de quem ficou perdido.
class AddFollowerSyncToSocialSellingProspects < ActiveRecord::Migration[7.1]
  def change
    change_table :social_selling_prospects, bulk: true do |t|
      t.string :opening_channel # api | navegador | manual
      t.boolean :opening_uncertain, null: false, default: false
      t.datetime :opening_injected_at # abertura pelo navegador presente na conversa (eco ou injeção)
      t.string :browser_thread_id
      t.boolean :is_private
      t.datetime :followed_at
      t.datetime :lost_at
      t.string :lost_reason
    end
    add_index :social_selling_prospects, %i[inbox_id origin]
    add_index :social_selling_prospects, %i[inbox_id lost_at]
  end
end
