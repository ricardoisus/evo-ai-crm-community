# frozen_string_literal: true

# Sinaliza negócios abertos sem interação (mensagem pública do cliente ou da equipe) há mais de
# `pipeline.follow_up_hours` horas e limpa a sinalização quando a conversa volta a andar.
class Pipelines::FollowUpFlagJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform
    Pipeline.where(follow_up_enabled: true).find_each { |pipeline| process(pipeline) }
  end

  private

  def process(pipeline)
    threshold = pipeline.follow_up_hours.hours.ago
    items = PipelineItem.where(pipeline_id: pipeline.id, deal_status: 'open', completed_at: nil)
    off_stage_ids = pipeline.pipeline_stages.where(follow_up_enabled: false).pluck(:id)
    last_by_item = last_message_by_item(items)

    items.includes(:pipeline_stage).find_each(batch_size: 200) do |item|
      # Etapas com o follow-up desligado nunca sinalizam (e perdem a sinalização que já tinham).
      stale = off_stage_ids.exclude?(item.pipeline_stage_id) &&
              [last_by_item[item.id], item.entered_at, item.created_at, item.follow_up_completed_at].compact.max < threshold
      if stale && item.follow_up_flagged_at.nil?
        flag(item)
      elsif stale
        # Já sinalizado antes de existir a atividade: garante uma atividade por sinalização.
        Pipelines::CreateFollowUpActivity.call(item)
      elsif item.follow_up_flagged_at.present?
        item.update_columns(follow_up_flagged_at: nil)
      end
    end

    # Negócios fechados não precisam de follow-up.
    PipelineItem.where(pipeline_id: pipeline.id).where.not(deal_status: 'open')
                .where.not(follow_up_flagged_at: nil).update_all(follow_up_flagged_at: nil)
  end

  def flag(item)
    item.update_columns(follow_up_flagged_at: Time.current)
    Pipelines::CreateFollowUpActivity.call(item)
  rescue StandardError => e
    Rails.logger.error "[FollowUpFlag] item=#{item.id} #{e.class}: #{e.message}"
  end

  def last_message_by_item(items)
    direct = Message.unscoped.where(private: false).where.not(message_type: Message.message_types[:activity])
    via_direct = direct.joins('INNER JOIN pipeline_items pi ON pi.conversation_id = messages.conversation_id')
                       .where('pi.id IN (?)', items.select(:id)).group('pi.id').maximum('messages.created_at')
    via_deals = direct.joins('INNER JOIN deal_conversations dc ON dc.conversation_id = messages.conversation_id')
                      .where('dc.pipeline_item_id IN (?)', items.select(:id)).group('dc.pipeline_item_id').maximum('messages.created_at')
    via_direct.merge(via_deals) { |_id, a, b| [a, b].max }
  end
end
