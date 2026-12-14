# frozen_string_literal: true

class AddAiToAutomationSessions < ActiveRecord::Migration[7.1]
  def change
    add_column :automation_sessions, :ai_since, :datetime
    add_column :automation_sessions, :last_reminder_at, :datetime
    add_column :automation_sessions, :ai_unclear_count, :integer, default: 0, null: false
    add_column :automation_sessions, :ai_facts, :jsonb, default: {}, null: false
  end
end
