# No automatic resend: a timeout may mean WhatsApp already accepted the alert.
class VetorialAgent::NotifyJob < ApplicationJob
  queue_as :high

  def perform(id)
    command = VetorialAgent::Command.find(id)
    claimed = command.with_lock do
      next false unless command.status == 'pending' && ENV['VETORIAL_AGENT_SEND_ENABLED'] == 'true'

      command.update!(status: 'sending')
    end
    deliver(command) if claimed
  end

  private

  def deliver(command)
    VetorialAgent::Transport.new(command.conversation).send_text(command.payload.fetch('text'), to: command.payload.fetch('to'))
    command.update!(status: 'sent')
  rescue StandardError
    command.update!(status: 'failed')
    warn_in_conversation(command)
  end

  def warn_in_conversation(command)
    conversation = command.conversation
    conversation.messages.create!(
      inbox: conversation.inbox, message_type: :outgoing, private: true, source: :imported,
      sender: AgentBot.find(ENV.fetch('VETORIAL_AGENT_BOT_ID')),
      content: 'Aviso não enviado ao responsável. Esta conversa está pausada e precisa de atendimento.',
      content_attributes: { 'whatsapp_observed' => true, 'vetorial_agent' => command.key }
    )
  end
end
