# frozen_string_literal: true

# Cria as atividades padrão da etapa (PipelineStage#default_activities) para um negócio que
# acabou de entrar nela. Idempotente: cada modelo gera no máximo uma tarefa por negócio e etapa.
class Pipelines::ApplyStageActivities
  def self.call(item)
    new(item).call
  end

  def initialize(item)
    @item = item
  end

  def call
    return [] unless @item.deal_open? && @item.completed_at.nil?

    stage = @item.pipeline_stage
    templates = stage&.normalized_default_activities
    return [] if templates.blank?

    creator = @item.owner || @item.assigned_by || @item.pipeline.created_by
    return [] unless creator

    existing = @item.tasks.pluck(:metadata).filter_map { |m| m.is_a?(Hash) ? m['stage_activity_key'] : nil }
    templates.each_with_index.filter_map do |template, index|
      key = "#{stage.id}:#{index}"
      next if existing.include?(key)

      @item.tasks.create!(
        title: template['title'], description: template['description'],
        task_type: template['task_type'], priority: template['priority'],
        due_date: template['due_in_hours'].to_i.hours.from_now,
        assigned_to: @item.owner, created_by: creator,
        metadata: { 'stage_activity_key' => key, 'stage_id' => stage.id, 'source' => 'stage_template' }
      )
    end
  end
end
