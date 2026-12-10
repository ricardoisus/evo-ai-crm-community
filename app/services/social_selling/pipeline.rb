# Card do Social Selling no pipeline configurado (Novo Lead -> Qualificação -> Ganho/Perdido). Falha não bloqueia o ciclo.
module SocialSelling::Pipeline
  STAGES = %w[novo qualificacao ganho perdido].freeze

  def self.move(setting, prospect, stage)
    pipeline_id = setting[:pipeline_id]
    stage_id = (setting[:stage_ids] || {})[stage]
    return if pipeline_id.blank? || stage_id.blank? || prospect.conversation_id.blank? || prospect.pipeline_stage == stage

    item = PipelineItem.find_by(id: prospect.pipeline_item_id) ||
           PipelineItem.find_by(pipeline_id: pipeline_id, conversation_id: prospect.conversation_id)
    if item
      item.update!(pipeline_stage_id: stage_id, entered_at: Time.current) if item.pipeline_stage_id.to_s != stage_id.to_s
    else
      item = PipelineItem.create!(pipeline_id: pipeline_id, pipeline_stage_id: stage_id, conversation_id: prospect.conversation_id,
                                  contact_id: prospect.contact_id, entered_at: Time.current)
    end
    prospect.pipeline_item_id = item.id
    prospect.pipeline_stage = stage
  rescue StandardError => e
    Rails.logger.warn("[SocialSelling] pipeline falhou #{e.class.name}")
  end
end
