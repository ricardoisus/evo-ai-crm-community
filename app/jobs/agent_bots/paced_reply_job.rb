# Entrega uma parte da resposta do agente com ritmo humano (AgentBots::ReplyPacing): "digitando" no Instagram, espera
# proporcional ao texto e então cria a mensagem (mesmo AgentBots::MessageCreator do postback). A parte seguinte vai num
# novo job, para nenhum job segurar o Sidekiq por mais de ~12 s.
#
# Idempotente e à prova de concorrência (etapa 11, 10/12/2026): cada parte leva content_attributes.paced_reply_key
# ("<chave da resposta>:<índice>"). Antes do "digitando", a execução pega uma trava no Redis só daquela parte (SET NX com
# prazo, Redis::LockManager) e confere de novo, já com a trava, se a parte saiu. Uma segunda execução da mesma parte ao
# mesmo tempo não pega a trava: não envia e volta à fila em BUSY_RETRY só para conferir (se a primeira caiu sem criar a
# mensagem, ela envia). A trava é solta ao fim (ensure), e expira em LOCK_TTL se o processo morrer. Um job repetido
# depois do envio (reinício do Sidekiq, falha depois de criar) acha a mensagem e só segue a cadeia.
# Uma resposta preparada sai inteira mesmo que a pessoa escreva de novo (como a Verônica); para se alguém da equipe
# respondeu na conversa depois que a resposta chegou, ou a conversa saiu do agente.
class AgentBots::PacedReplyJob < ApplicationJob
  queue_as :high

  LOCK_TTL = 120 # s; maior que o teto do "digitando" (12 s) + typing_on (5 s) + criação da mensagem
  BUSY_RETRY = 30.seconds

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
      lock_key = "agent_bots:paced_reply:#{conversation.id}:#{part_key}"
      unless lock_manager.lock(lock_key, LOCK_TTL)
        # outra execução está entregando esta parte agora: não envia; volta depois só para conferir
        self.class.set(wait: BUSY_RETRY).perform_later(conversation_id, agent_bot_id, parts, index, key, received_at.iso8601(3))
        return
      end

      begin
        unless sent?(conversation, part_key) # conferido de novo com a trava
          pacing = AgentBots::ReplyPacing.for(conversation)
          pacing.send_typing(conversation)
          pause(pacing.typing_seconds(parts[index], index))
          return if human_took_over?(conversation.reload, received_at)

          AgentBots::MessageCreator.new(agent_bot).create_bot_reply(parts[index], conversation,
                                                                    content_attributes: { 'paced_reply_key' => part_key })
        end
      ensure
        lock_manager.unlock(lock_key)
      end
    end

    if index + 1 < parts.size
      self.class.perform_later(conversation_id, agent_bot_id, parts, index + 1, key, received_at.iso8601(3))
    else
      SocialSelling::LeadHandoff.after_bot_reply(conversation.reload)
      SocialSelling::Diagnostic.after_bot_reply(conversation)
    end
  end

  private

  def pause(seconds)
    sleep(seconds) if seconds.to_f.positive?
  end

  def lock_manager
    @lock_manager ||= Redis::LockManager.new
  end

  # Coluna json com store (o texto pode vir codificado de novo, com \"): a chave tem de terminar em aspas (ou na barra
  # de escape delas), para "k:1" não casar com "k:10".
  def sent?(conversation, part_key)
    pattern = "#{Regexp.escape(part_key)}[\\\\\"]"
    conversation.messages.where(message_type: :outgoing)
                .where('content_attributes::text ~ ?', pattern).exists?
  end

  # Mensagem pública de alguém da equipe (User) depois que a resposta chegou: a pessoa assumiu, o resto não sai.
  def human_took_over?(conversation, received_at)
    conversation.messages.where(private: false, message_type: :outgoing, sender_type: 'User')
                .where('created_at > ?', received_at).exists?
  end
end
