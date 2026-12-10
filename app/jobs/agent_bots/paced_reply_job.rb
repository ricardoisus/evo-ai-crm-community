# Entrega uma parte da resposta do agente com ritmo humano (AgentBots::ReplyPacing): "digitando" no Instagram, espera
# proporcional ao texto e então cria a mensagem (mesmo AgentBots::MessageCreator do postback). A parte seguinte vai num
# novo job, para nenhum job segurar o Sidekiq por mais de ~12 s.
#
# Idempotente: cada parte leva content_attributes.paced_reply_key; um job repetido (reinício do Sidekiq no meio da
# espera) não duplica a mensagem. Uma resposta preparada sai inteira mesmo que a pessoa escreva de novo (como a
# Verônica); para se alguém da equipe respondeu na conversa depois que a resposta chegou, ou a conversa saiu do agente.
class AgentBots::PacedReplyJob < ApplicationJob
  queue_as :high

  def perform(conversation_id, agent_bot_id, parts, index = 0, key = nil, received_at = nil)
    conversation = Conversation.find_by(id: conversation_id)
    agent_bot = AgentBot.find_by(id: agent_bot_id)
    parts = Array(parts).map(&:to_s)
    return if conversation.nil? || agent_bot.nil? || parts[index].blank?

    key ||= SecureRandom.hex(8)
    received_at = received_at.present? ? Time.zone.parse(received_at.to_s) : Time.current
    part_key = "#{key}:#{index}"
    return if human_took_over?(conversation, received_at)

    unless sent?(conversation, part_key)
      pacing = AgentBots::ReplyPacing.for(conversation)
      pacing.send_typing(conversation)
      pause(pacing.typing_seconds(parts[index], index))
      return if human_took_over?(conversation.reload, received_at)

      AgentBots::MessageCreator.new(agent_bot).create_bot_reply(parts[index], conversation,
                                                                content_attributes: { 'paced_reply_key' => part_key })
    end

    if index + 1 < parts.size
      self.class.perform_later(conversation_id, agent_bot_id, parts, index + 1, key, received_at.iso8601(3))
    else
      SocialSelling::LeadHandoff.after_bot_reply(conversation.reload)
    end
  end

  private

  def pause(seconds)
    sleep(seconds) if seconds.to_f.positive?
  end

  def sent?(conversation, part_key)
    conversation.messages.where(message_type: :outgoing)
                .where('content_attributes::text LIKE ?', "%#{part_key}%").exists? # coluna json com store (texto codificado)
  end

  # Mensagem pública de alguém da equipe (User) depois que a resposta chegou: a pessoa assumiu, o resto não sai.
  def human_took_over?(conversation, received_at)
    conversation.messages.where(private: false, message_type: :outgoing, sender_type: 'User')
                .where('created_at > ?', received_at).exists?
  end
end
