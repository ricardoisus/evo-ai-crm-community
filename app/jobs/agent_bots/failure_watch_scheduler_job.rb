# A cada minuto: roda o vigia de falhas (AgentBots::FailureWatchService) nas conversas abertas/pendentes,
# com atividade nas últimas 24 h, dos canais cujos agentes têm bot_config.failure_watch.enabled = true.
class AgentBots::FailureWatchSchedulerJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform
    AgentBot.where("bot_config -> 'failure_watch' ->> 'enabled' = 'true'").find_each do |agent_bot|
      inbox_ids = agent_bot.agent_bot_inboxes.active.pluck(:inbox_id)
      next if inbox_ids.empty?

      Conversation.where(inbox_id: inbox_ids, status: %i[open pending])
                  .where('last_activity_at > ?', 24.hours.ago)
                  .find_each(batch_size: 100) do |conversation|
        AgentBots::FailureWatchService.new(conversation: conversation, agent_bot: agent_bot).perform
      rescue StandardError => e
        Rails.logger.error("[FailureWatch] conversa=#{conversation.id.to_s.first(8)} erro=#{e.class.name}")
      end
    end
  end
end
