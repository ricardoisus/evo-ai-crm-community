# A cada minuto: cadastros de lead do Social Selling com algo pendente (additional_attributes.social_lead.watch = true):
# fim da espera pelo e-mail sem job, e-mail escrito na conversa sem a ferramenta, IA a desligar, e-mail tardio.
class SocialSelling::LeadWatchJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform
    Conversation.where("additional_attributes -> 'social_lead' ->> 'watch' = 'true'").limit(200).find_each do |conversation|
      SocialSelling::LeadHandoff.new(conversation).watch!
    rescue StandardError => e
      Rails.logger.error("[SocialLead] conversa=#{conversation.id.to_s.first(8)} erro=#{e.class.name}: #{e.message.first(200)}")
    end
  end
end
