# frozen_string_literal: true

# Painel "avanço por etapa, por dia": entradas por etapa dentro de um período.
class AddStageEntryIndexToStageMovements < ActiveRecord::Migration[7.1]
  disable_ddl_transaction!

  def change
    add_index :stage_movements, %i[to_stage_id created_at],
              name: 'index_stage_movements_on_to_stage_id_and_created_at',
              algorithm: :concurrently, if_not_exists: true
  end
end
