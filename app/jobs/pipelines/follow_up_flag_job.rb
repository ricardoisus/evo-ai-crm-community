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
    last_by_item = last_message_by_item(items)

    items.find_each(batch_size: 200) do |item|
      last = [last_by_item[item.id], item.entered_at, item.created_at].compact.max
      stale = last < threshold
      if stale && item.follow_up_flagged_at.nil?
        item.update_columns(follow_up_flagged_at: Time.current)
      elsif !stale && item.follow_up_flagged_at.present?
        item.update_columns(follow_up_flagged_at: nil)
      end
    end

    # Negócios fechados não precisam de follow-up.
    PipelineItem.where(pipeline_id: pipeline.id).where.not(deal_status: 'open')
                .where.not(follow_up_flagged_at: nil).update_all(follow_up_flagged_at: nil)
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
