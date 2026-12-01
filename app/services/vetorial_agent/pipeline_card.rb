# Keeps the commercial card in step with what the agent learned. Forward only:
# a card a person already moved further is never pulled back.
class VetorialAgent::PipelineCard
  NEW_STAGE = 'Novo Lead'.freeze
  QUALIFYING = 'Qualificação'.freeze
  BOOKED = 'Reunião agendada'.freeze

  def initialize(conversation)
    @conversation = conversation
  end

  def items
    @conversation.pipeline_items.active.where(pipeline_id: pipeline_id)
  end

  def ensure!
    existing = items.first
    return existing if existing

    pipeline = Pipeline.find_by(id: pipeline_id)
    return unless pipeline

    stage = pipeline.pipeline_stages.find_by(name: NEW_STAGE) || pipeline.pipeline_stages.order(:position).first
    pipeline.add_conversation(@conversation, stage) || nil
  end

  def advance(name)
    items.find_each do |item|
      target = item.pipeline.pipeline_stages.find_by(name: name)
      item.move_to_stage(target) if target && target.position > item.pipeline_stage.position
    end
  end

  def moved_by_person?
    items.any? { |item| item.stage_movements.where.not(moved_by_id: nil).exists? }
  end

  private

  def pipeline_id
    ENV.fetch('VETORIAL_AGENT_PIPELINE_ID', nil)
  end
end
