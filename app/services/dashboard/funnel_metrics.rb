# frozen_string_literal: true

module Dashboard
  # Visão comercial do painel: leads de hoje/ontem, funil por etapa, ganhos/perdidos e follow-ups.
  # Hoje/ontem e a tabela diária seguem o fuso do app e ignoram o período do filtro (são "agora").
  class FunnelMetrics
    DAILY_DAYS = 14
    NO_SOURCE = 'Sem origem'

    def initialize(filters:)
      @filters = filters
    end

    def call
      {
        today: day_summary(Time.zone.today),
        yesterday: day_summary(Time.zone.yesterday),
        daily: daily_table,
        period: period_kpis(@filters.time_range),
        previous_period: period_kpis(previous_range),
        stages: stage_funnel,
        owners: owners,
        needs_follow_up: items.deal_open.where.not(follow_up_flagged_at: nil).count,
        overdue_tasks: PipelineTask.where(pipeline_item_id: items.deal_open.select(:id)).past_due.count
      }
    end

    private

    def base_items
      scope = PipelineItem.all
      pid = @filters.params[:pipeline_id].presence
      scope = scope.where(pipeline_id: pid) if pid
      scope = scope.where(owner_id: @filters.params[:user_id]) if @filters.params[:user_id].present?
      scope
    end

    def items
      base_items
    end

    def day_range(date)
      date.in_time_zone.beginning_of_day..date.in_time_zone.end_of_day
    end

    def source_sql
      "COALESCE(NULLIF(pipeline_items.custom_fields->>'cra_source',''), NULLIF(pipeline_items.custom_fields->>'utm_source',''), '#{NO_SOURCE}')"
    end

    def day_summary(date)
      scope = base_items.where(created_at: day_range(date))
      {
        date: date.iso8601,
        count: scope.count,
        by_source: scope.group(Arel.sql(source_sql)).count.map { |k, v| { name: k, count: v } }.sort_by { |r| -r[:count] }
      }
    end

    def daily_table
      from = Time.zone.today - (DAILY_DAYS - 1)
      range = from.in_time_zone.beginning_of_day..Time.zone.today.in_time_zone.end_of_day
      rows = base_items.where(created_at: range)
                       .group(Arel.sql("DATE(pipeline_items.created_at AT TIME ZONE '#{Time.zone.tzinfo.name}')"), Arel.sql(source_sql))
                       .count
      by_date = Hash.new { |h, k| h[k] = {} }
      rows.each { |(date, source), count| by_date[date.to_date][source] = count }
      (from..Time.zone.today).map do |date|
        sources = by_date[date]
        { date: date.iso8601, total: sources.values.sum,
          by_source: sources.map { |k, v| { name: k, count: v } }.sort_by { |r| -r[:count] } }
      end.reverse
    end

    def previous_range
      range = @filters.time_range
      span = range.end - range.begin
      (range.begin - span - 1)..(range.begin - 1)
    end

    def period_kpis(range)
      created = base_items.where(created_at: range)
      won = base_items.deal_won.where(completed_at: range)
      lost = base_items.deal_lost.where(completed_at: range)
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
        avg_cycle_days: cycle.empty? ? 0 : (cycle.sum / cycle.size).round(1),
        open_value: base_items.deal_open.sum(:value).to_f.round(2),
        open_deals: base_items.deal_open.count
      }
    end

    def stage_funnel
      pid = @filters.params[:pipeline_id].presence
      stages = PipelineStage.where(pipeline_id: pid || Pipeline.default.select(:id)).ordered
      stages = PipelineStage.where(pipeline_id: Pipeline.active.order(:created_at).limit(1).select(:id)).ordered if stages.empty?
      entered = StageMovement.where(to_stage_id: stages.select(:id), created_at: @filters.time_range)
                             .group(:to_stage_id).distinct.count(:pipeline_item_id)
      current = base_items.deal_open.where(pipeline_stage_id: stages.select(:id)).group(:pipeline_stage_id).count
      flagged = base_items.deal_open.where(pipeline_stage_id: stages.select(:id)).where.not(follow_up_flagged_at: nil)
                          .group(:pipeline_stage_id).count
      stages.map do |stage|
        { id: stage.id, name: stage.name, color: stage.color, stage_type: stage.stage_type,
          entered: entered[stage.id].to_i, current: current[stage.id].to_i, needs_follow_up: flagged[stage.id].to_i }
      end
    end

    def owners
      rows = base_items.where(created_at: @filters.time_range).or(base_items.deal_open)
                       .group(:owner_id, :deal_status).count
      users = User.where(id: rows.keys.map(&:first).compact).index_by(&:id)
      rows.group_by { |(owner_id, _), _| owner_id }.map do |owner_id, grouped|
        counts = grouped.to_h { |(_, status), n| [status, n] }
        { id: owner_id, name: users[owner_id]&.name || 'Sem responsável',
          open: counts['open'].to_i, won: counts['won'].to_i, lost: counts['lost'].to_i }
      end.sort_by { |o| -o[:open] }
    end
  end
end
