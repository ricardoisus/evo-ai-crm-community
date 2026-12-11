# frozen_string_literal: true

# Typebot input block of the open question: lets the reminders keep the original question when the Typebot repeats it
# after an invalid answer (its balloon is then the error message).
class AddInputIdToAutomationSessions < ActiveRecord::Migration[7.1]
  def change
    add_column :automation_sessions, :input_id, :string
    add_column :automation_sessions, :reminder_question, :text
  end
end
