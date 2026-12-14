# frozen_string_literal: true

module Automations
  # Who wrote an outgoing message: the automation (and the other bots) or a person of the team.
  module Authorship
    module_function

    def team?(message, conversation)
      message.outgoing? && !automation?(message) && !greeting?(message, conversation)
    end

    # Replies typed on the CRM screen never pass through the ingress, so the conversation itself is read.
    def team_wrote_since?(conversation, time)
      conversation.messages.outgoing.where(private: false).where('messages.created_at >= ?', time)
                  .any? { |message| team?(message, conversation) }
    end

    def automation?(message)
      message.content_attributes['automation'] == true ||
        message.content_attributes['cra_qualification'] == true ||
        message.content_attributes['vetorial_agent'] == true ||
        message.sender_type == 'AgentBot'
    end

    def greeting?(message, conversation)
      return false if message.content.blank?

      channel = conversation.inbox.channel
      hashes = Array(channel.provider_config['automation_greeting_hashes']).presence ||
               Array(channel.provider_config['cra_qualification_greeting_hashes'])
      hashes.include?(Digest::SHA256.hexdigest(message.content))
    end
  end
end
