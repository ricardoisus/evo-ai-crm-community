# Lê o histórico do Direct de uma conversa retida por SocialSelling::HistoryImport.hold?, grava/sincroniza e entrega ao
# agente a(s) mensagem(ns) retida(s). Ver SocialSelling::HistoryImport.
class SocialSelling::HistoryImportJob < ApplicationJob
  queue_as :high

  def perform(conversation_id, attempt = 0)
    conversation = Conversation.find_by(id: conversation_id)
    return unless conversation

    st = SocialSelling::HistoryImport.state(conversation)
    return unless st['status'] == 'pendente'

    setting = SocialSelling::HistoryImport.setting_for(conversation.inbox_id)
    username = SocialSelling::HistoryImport.username_for(conversation)
    return finish(conversation, 'sem_configuracao') unless setting && username

    thread_key = SocialSellingDirectThread.where(inbox_id: conversation.inbox_id, username: username).pick(:thread_key)
    data = SocialSelling::Gateway.new(setting).thread(username, thread_key: thread_key, limit: SocialSelling::HistoryImport::LIMIT)
    count = SocialSelling::HistoryImport.import!(conversation, data)
    Rails.logger.info("[SocialSelling] histórico conversa=#{conversation.id.to_s.first(8)} importadas=#{count} lidas=#{Array(data['messages']).size}")
    finish(conversation, 'importado', count: count, read: Array(data['messages']).size)
  rescue SocialSelling::Gateway::NotFound
    finish(conversation, 'sem_conversa_no_direct')
  rescue SocialSelling::Gateway::Blocked => e
    SocialSelling::Browser.block!(setting, e.motivo) if setting
    fallback(conversation, 'navegador_bloqueado')
  rescue SocialSelling::Gateway::Busy, SocialSelling::Gateway::Unavailable => e
    wait = SocialSelling::HistoryImport::RETRY_WAITS[attempt]
    return fallback(conversation, e.code) unless wait

    SocialSelling::HistoryImport.write_state(conversation, st.merge('attempts' => attempt + 1, 'last_error' => e.code))
    self.class.set(wait: wait).perform_later(conversation_id, attempt + 1)
  rescue SocialSelling::Gateway::Error => e
    fallback(conversation, e.code)
  rescue StandardError => e
    Rails.logger.error("[SocialSelling] histórico conversa=#{conversation_id.to_s.first(8)} #{e.class.name}: #{e.message.first(200)}")
    fallback(conversation, 'erro_interno') if conversation
  end

  private

  def fallback(conversation, reason)
    SocialSelling::HistoryImport.add_fallback_note(conversation)
    finish(conversation, 'sem_historico', reason: reason)
  end

  # Grava o resultado e entrega as mensagens retidas (em ordem), como o AgentBotListener faria.
  def finish(conversation, outcome, extra = {})
    held = []
    agent_bot_id = nil
    conversation.with_lock do
      st = SocialSelling::HistoryImport.state(conversation)
      held = Array(st['held'])
      agent_bot_id = st['agent_bot_id']
      SocialSelling::HistoryImport.write_state(conversation, st.except('held').merge(
        'status' => outcome, 'finished_at' => Time.current.iso8601, 'dispatched' => held.size
      ).merge(extra.transform_keys(&:to_s)))
    end
    dispatch(conversation, agent_bot_id, held)
  end

  def dispatch(conversation, agent_bot_id, message_ids)
    agent_bot = AgentBot.find_by(id: agent_bot_id)
    agent_bot_inbox = conversation.inbox.agent_bot_inbox
    return unless agent_bot && agent_bot_inbox&.active?
    return unless agent_bot_inbox.should_process_conversation?(conversation.reload) # IA desligada/humano no meio tempo

    Message.where(id: message_ids).order(:created_at).each do |message|
      if transcribe_first?(agent_bot_inbox, agent_bot, message)
        AgentBots::TranscribeAudioAndDispatchJob.perform_later(agent_bot.id, message.id, 'message_created')
      else
        AgentBotListener.instance.dispatch_bot_payload(agent_bot, message.webhook_data.merge(event: 'message_created'))
      end
    end
  end

  def transcribe_first?(agent_bot_inbox, agent_bot, message)
    agent_bot_inbox.audio_transcription_active? && agent_bot_inbox.agent_bot_id == agent_bot.id &&
      message.attachments.any?(&:audio?)
  end
end
