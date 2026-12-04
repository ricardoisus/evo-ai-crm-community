class VetorialAgent::State < ApplicationRecord
  self.table_name = 'vetorial_agent_states'
  belongs_to :conversation

  # Oldest version whose prepared reply may still go out: every change after it was a new message from the contact.
  def reply_floor
    kinds = VetorialAgent::Event.where(conversation_id: conversation_id).order(created_at: :desc).limit(100)
                                .pluck(:payload).to_h { |payload| [payload['version'], payload['kind']] }
    floor = version
    floor -= 1 while kinds[floor] == 'incoming'
    floor
  end

  def reply_current?(prepared)
    prepared == version || (!paused && prepared.is_a?(Integer) && prepared.between?(reply_floor, version))
  end
end
