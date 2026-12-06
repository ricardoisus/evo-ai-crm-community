# frozen_string_literal: true

module Dashboard
  # Avanço por etapa, por dia: quantos negócios ENTRARAM em cada etapa do funil em cada dia.
  # Fonte: StageMovement (to_stage_id + created_at). A criação do negócio também gera um movimento
  # de entrada (from_stage nulo), então "Novo lead" já conta a chegada. Dias no fuso de São Paulo.
  # Célula = negócios distintos que entraram na etapa naquele dia; totais = soma das células.
  class StageFlow
    ITEMS_LIMIT = 200

    def initialize(filters:)
      @filters = filters
    end

    def pipeline
      @pipeline ||= begin
        pid = @filters.params[:pipeline_id].presence
        (pid && Pipeline.find_by(id: pid)) || Pipeline.default.first || Pipeline.active.order(:created_at).first
      end
    end

    def call
      return empty_payload unless pipeline

      stages = PipelineStage.where(pipeline_id: pipeline.id).ordered.to_a
      dates = @filters.local_dates
      cells = daily_counts(stages, @filters.time_range)
      previous_cells = daily_counts(stages, @filters.previous_time_range)
      current = @filters.funnel_items_scope(scope_pipeline: false).where(pipeline_id: pipeline.id).deal_open
                        .group(:pipeline_stage_id).count

      rows = stages.map do |stage|
        daily = dates.map { |date| cells[[stage.id, date]].to_i }
        {
          id: stage.id, name: stage.name, color: stage.color, stage_type: stage.stage_type, position: stage.position,
          daily: daily, total: daily.sum,
          previous_total: previous_cells.select { |(sid, _), _| sid == stage.id }.values.sum,
          current: current[stage.id].to_i
        }
      end

      day_totals = dates.each_index.map { |idx| rows.sum { |row| row[:daily][idx] } }

      {
        pipeline: { id: pipeline.id, name: pipeline.name },
        timezone: Dashboard::Zone::NAME,
        period: { since: @filters.time_range.begin.to_i, until: @filters.time_range.end.to_i, days: dates.size },
        days: dates.map(&:iso8601),
        stages: rows,
        day_totals: day_totals,
        total: day_totals.sum,
        previous_total: rows.sum { |row| row[:previous_total] },
        max_cell: rows.flat_map { |row| row[:daily] }.max.to_i
      }
    end

    # Lista de negócios de uma célula (etapa x dia). `date` é um dia local (YYYY-MM-DD).
    def items_for(stage_id:, date:)
      return [] unless pipeline

      day = Date.iso8601(date.to_s)
      range = day.in_time_zone.beginning_of_day..day.in_time_zone.end_of_day
      movements = movements_scope(PipelineStage.where(id: stage_id, pipeline_id: pipeline.id), range)
                  .includes(:from_stage, pipeline_item: %i[pipeline_stage owner])
                  .order(:created_at)
      seen = {}
      movements.each_with_object([]) do |movement, list|
        item = movement.pipeline_item
        next if seen[item.id]

        seen[item.id] = true
        list << item_payload(movement, item)
        break list if list.size >= ITEMS_LIMIT
      end
    rescue ArgumentError
      []
    end

    private

    def movements_scope(stages, range)
      scope = StageMovement.where(to_stage_id: stages.select(:id), created_at: range)
      if filtered_by_item?
        scope = scope.where(pipeline_item_id: @filters.funnel_items_scope(scope_pipeline: false).select(:id))
      end
      scope
    end

    def filtered_by_item?
      %i[team_id inbox_id user_id].any? { |key| @filters.params[key].present? }
    end

    def daily_counts(stages, range)
      movements_scope(PipelineStage.where(id: stages.map(&:id)), range)
        .group(:to_stage_id, Arel.sql("DATE(#{Dashboard::Zone.local_sql('stage_movements.created_at')})"))
        .distinct.count(:pipeline_item_id)
        .transform_keys { |(stage_id, date)| [stage_id, date.to_date] }
    end

    def item_payload(movement, item)
      {
        id: item.id,
        title: item.title,
        moved_at: movement.created_at.in_time_zone.iso8601,
        movement_type: movement.movement_type,
        from_stage: movement.from_stage&.name,
        current_stage: item.pipeline_stage&.name,
        deal_status: item.deal_status,
        owner: item.owner&.name,
        conversation_id: item.conversation_id
      }
    end

    def empty_payload
      { pipeline: nil, timezone: Dashboard::Zone::NAME, period: nil, days: [], stages: [], day_totals: [],
        total: 0, previous_total: 0, max_cell: 0 }
    end
  end
end
