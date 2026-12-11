# frozen_string_literal: true

# "Abandon notice": one webhook per session when the lead stops answering or the conversation shows confusion
# (audio/stickers instead of answers, "I don't understand"). `signals` counts those hints; `abandon_notified_at` makes
# the notice once-only; `abandon_tries` bounds the retries after a connection error.
class AddAbandonToAutomationSessions < ActiveRecord::Migration[7.1]
  def change
    add_column :automation_sessions, :signals, :jsonb, default: {}, null: false
    add_column :automation_sessions, :abandon_notified_at, :datetime
    add_column :automation_sessions, :abandon_tries, :integer, default: 0, null: false
  end
end
