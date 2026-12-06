# frozen_string_literal: true

module Dashboard
  # Visão comercial do painel: leads de hoje/ontem, funil por etapa, ganhos/perdidos e follow-ups.
  # Dias seguem o fuso America/Sao_Paulo (Dashboard::Zone). Hoje/ontem ignoram o período do filtro
  # ("agora"); a série diária e os KPIs seguem o período filtrado.
  class FunnelMetrics
    MAX_DAILY_DAYS = 92
    NO_SOURCE = 'Sem origem'

    def initialize(filters:)
      @filters = filters
    end

    def call
      {
        today: day_summary(Time.zone.today),
        yesterday: day_summary(Time.zone.yesterday),
        daily: daily_table,
        period: period_kpis(@filters.time_range).merge(open_snapshot),
        previous_period: period_kpis(@filters.previous_time_range),
        stages_pipeline: stages_pipeline_info,
        stages: stage_funnel,
        owners: owners,
        needs_follow_up: items.deal_open.where.not(follow_up_flagged_at: nil).count,
        overdue_tasks: PipelineTask.where(pipeline_item_id: items.deal_open.select(:id)).past_due.count
      }
    end

    private

    def items
      @items ||= @filters.funnel_items_scope
    end

    def day_range(date)
      date.in_time_zone.beginning_of_day..date.in_time_zone.end_of_day
    end

    def source_sql
      "COALESCE(NULLIF(pipeline_items.custom_fields->>'cra_source',''), NULLIF(pipeline_items.custom_fields->>'utm_source',''), '#{NO_SOURCE}')"
    end

    def day_summary(date)
      scope = items.where(created_at: day_range(date))
      {
        date: date.iso8601,
        count: scope.count,
        by_source: scope.group(Arel.sql(source_sql)).count.map { |k, v| { name: k, count: v } }.sort_by { |r| -r[:count] }
      }
    end

    # Leads criados por dia no período filtrado (até MAX_DAILY_DAYS), do mais antigo ao mais novo.
    def daily_table
      last = [@filters.time_range.end.to_date, Time.zone.today].min
      first = [@filters.time_range.begin.to_date, last - (MAX_DAILY_DAYS - 1)].max
      range = first.in_time_zone.beginning_of_day..last.in_time_zone.end_of_day
      rows = items.where(created_at: range)
                  .group(Arel.sql("DATE(#{Dashboard::Zone.local_sql('pipeline_items.created_at')})"), Arel.sql(source_sql))
                  .count
      by_date = Hash.new { |h, k| h[k] = {} }
      rows.each { |(date, source), count| by_date[date.to_date][source] = count }
      (first..last).map do |date|
        sources = by_date[date]
        { date: date.iso8601, total: sources.values.sum,
          by_source: sources.map { |k, v| { name: k, count: v } }.sort_by { |r| -r[:count] } }
      end
    end

    def period_kpis(range)
      created = items.where(created_at: range)
      won = items.deal_won.where(completed_at: range)
      lost = items.deal_lost.where(completed_at: range)
      won_count = won.count
      lost_count = lost.count
      closed = won_count + lost_count
      cycle = won.pluck(:created_at, :completed_at).map { |c, d| (d - c) / 1.day }
      {
        new_leads: created.count,
        won: won_count,
        lost: lost_count,
        won_value: won.sum(:value).to_f.round(2),
        conversion_rate: closed.zero? ? 0 : ((won_count.to_f / closed) * 100).round(1),
        avg_cycle_days: cycle.empty? ? 0 : (cycle.sum / cycle.size).round(1)
      }
    end

    # Carteira aberta de agora (não depende do período).
    def open_snapshot
      { open_value: items.deal_open.sum(:value).to_f.round(2), open_deals: items.deal_open.count }
    end

    def stages_pipeline
      @stages_pipeline ||= begin
        pid = @filters.params[:pipeline_id].presence
        pipeline = Pipeline.find_by(id: pid) if pid
        pipeline ||= Pipeline.default.first if Pipeline.respond_to?(:default)
        pipeline = nil if pipeline && !PipelineStage.exists?(pipeline_id: pipeline.id)
        pipeline || Pipeline.active.order(:created_at).first
      end
    end

    def stages_pipeline_info
      stages_pipeline && { id: stages_pipeline.id, name: stages_pipeline.name }
    end

    def stage_funnel
      return [] unless stages_pipeline

      stages = PipelineStage.where(pipeline_id: stages_pipeline.id).ordered
      moved_items = items.where(pipeline_id: stages_pipeline.id)
      entered = StageMovement.where(to_stage_id: stages.select(:id), created_at: @filters.time_range,
                                    pipeline_item_id: moved_items.select(:id))
                             .group(:to_stage_id).distinct.count(:pipeline_item_id)
      open_here = moved_items.deal_open.where(pipeline_stage_id: stages.select(:id))
      current = open_here.group(:pipeline_stage_id).count
      flagged = open_here.where.not(follow_up_flagged_at: nil).group(:pipeline_stage_id).count
      stages.map do |stage|
        { id: stage.id, name: stage.name, color: stage.color, stage_type: stage.stage_type,
          entered: entered[stage.id].to_i, current: current[stage.id].to_i, needs_follow_up: flagged[stage.id].to_i }
      end
    end

    # Abertos = carteira de agora; ganhos/perdidos = fechados dentro do período (mesma regra dos KPIs).
    def owners
      open_rows = items.deal_open.group(:owner_id).count
      closed_rows = items.where(deal_status: %w[won lost], completed_at: @filters.time_range).group(:owner_id, :deal_status).count
      owner_ids = (open_rows.keys + closed_rows.keys.map(&:first)).uniq
      users = User.where(id: owner_ids.compact).index_by(&:id)
      owner_ids.map do |owner_id|
        { id: owner_id, name: users[owner_id]&.name || 'Sem responsável',
          open: open_rows[owner_id].to_i,
          won: closed_rows[[owner_id, 'won']].to_i,
          lost: closed_rows[[owner_id, 'lost']].to_i }
      end.sort_by { |o| [-o[:open], -o[:won]] }
    end
  end
end
