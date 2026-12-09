# A cada minuto: roda o vigia de falhas (AgentBots::FailureWatchService) nas conversas abertas/pendentes,
# com atividade nas últimas 24 h, dos canais cujo vínculo canal↔agente tem failure_watch.enabled = true
# (ou, alternativa antiga, o agent_bots.bot_config.failure_watch.enabled).
class AgentBots::FailureWatchSchedulerJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform
    AgentBotInbox.active.includes(:agent_bot).find_each do |agent_bot_inbox|
      agent_bot = agent_bot_inbox.agent_bot
      next if agent_bot.nil?

      config = AgentBots::FailureWatchService.config_for(agent_bot: agent_bot, agent_bot_inbox: agent_bot_inbox)
      next unless AgentBots::FailureWatchService.enabled?(config)

      Conversation.where(inbox_id: agent_bot_inbox.inbox_id, status: %i[open pending])
                  .where('last_activity_at > ?', 24.hours.ago)
                  .find_each(batch_size: 100) do |conversation|
        AgentBots::FailureWatchService.new(conversation: conversation, agent_bot: agent_bot).perform
      rescue StandardError => e
        Rails.logger.error("[FailureWatch] conversa=#{conversation.id.to_s.first(8)} erro=#{e.class.name}")
      end
    end
  end
end
