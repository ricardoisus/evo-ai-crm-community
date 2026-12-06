class AddStageActivitiesAndFollowUpToPipelines < ActiveRecord::Migration[7.1]
  def change
    add_column :pipeline_stages, :default_activities, :jsonb, default: [], null: false
    add_column :pipelines, :follow_up_enabled, :boolean, default: true, null: false
    add_column :pipelines, :follow_up_hours, :integer, default: 18, null: false
    add_column :pipeline_items, :follow_up_flagged_at, :datetime
    add_index :pipeline_items, :follow_up_flagged_at, where: 'follow_up_flagged_at IS NOT NULL',
                                                      name: 'idx_pipeline_items_follow_up_flagged'
  end
end
