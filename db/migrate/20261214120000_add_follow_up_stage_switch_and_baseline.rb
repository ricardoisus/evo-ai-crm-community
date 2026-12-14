class AddFollowUpStageSwitchAndBaseline < ActiveRecord::Migration[7.1]
  def change
    add_column :pipeline_stages, :follow_up_enabled, :boolean, default: true, null: false
    # Marco da última conclusão de follow-up: a contagem de horas recomeça dele.
    add_column :pipeline_items, :follow_up_completed_at, :datetime
  end
end
