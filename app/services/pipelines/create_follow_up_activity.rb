# frozen_string_literal: true

# Cria a atividade "Follow-up" do negócio quando ele é sinalizado como parado.
# Idempotente: enquanto houver uma atividade de follow-up automática pendente no negócio, não cria outra.
class Pipelines::CreateFollowUpActivity
  TITLE = 'Fazer follow-up'
  SOURCE = 'follow_up_flag'

  def self.call(item)
    new(item).call
  end

  def initialize(item)
    @item = item
  end

  def call
    return nil unless @item.deal_open? && @item.completed_at.nil?
    return nil if already_created?

    creator = @item.owner || @item.assigned_by || @item.pipeline.created_by
    return nil unless creator

    hours = @item.pipeline.follow_up_hours
    @item.tasks.create!(
      title: TITLE,
      description: "Sem interação há mais de #{hours} horas nesta etapa. Retome o contato e marque como concluída.",
      task_type: :follow_up, priority: :high, due_date: Time.current,
      assigned_to: @item.owner, created_by: creator,
      metadata: { 'source' => SOURCE, 'stage_id' => @item.pipeline_stage_id, 'flagged_at' => Time.current.iso8601 }
    )
  end

  private

  # Uma atividade automática por sinalização: se já existe uma criada depois que o negócio foi sinalizado
  # (mesmo concluída ou cancelada), não cria outra; sem sinalização registrada, basta não haver pendente.
  def already_created?
    scope = @item.tasks.task_type_follow_up.where("metadata ->> 'source' = ?", SOURCE)
    return scope.where('created_at >= ?', @item.follow_up_flagged_at).exists? if @item.follow_up_flagged_at

    scope.status_pending.exists?
  end
end
