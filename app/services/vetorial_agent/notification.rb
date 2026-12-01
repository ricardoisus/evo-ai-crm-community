# Tells the responsible person, on WhatsApp, that a conversation needs a human.
# One command per cause: it is never resent, because delivery may be uncertain.
class VetorialAgent::Notification
  def self.enqueue(conversation, reason:, key:)
    number = VetorialAgent::Deployment.for_conversation(conversation)&.payload&.dig('activation', 'notify_number')
    return if number.blank?

    command = VetorialAgent::Command.find_or_create_by!(key: "notify:#{key}") do |record|
      record.conversation = conversation
      record.kind = 'notify'
      record.payload = { 'to' => number, 'text' => text(conversation, reason) }
    end
    VetorialAgent::NotifyJob.perform_later(command.id) if command.previously_new_record?
  end

  def self.text(conversation, reason)
    contact = conversation.contact
    link = "#{ENV.fetch('FRONTEND_URL', '').to_s.delete_suffix('/')}/conversations/#{conversation.id}"
    "Verônica precisa de você.\n#{contact.name} (#{contact.phone_number})\nMotivo: #{reason.to_s.squish.first(300)}\n#{link}"
  end
end
