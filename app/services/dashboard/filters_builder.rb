# frozen_string_literal: true

module Dashboard
  class FiltersBuilder
    DEFAULT_RANGE_DAYS = 30

    attr_reader :params

    def initialize(account: nil, params:)
      @params = params
    end

    def time_range
      @time_range ||= begin
        parsed_since = parse_datetime(params[:since])
        parsed_until = parse_datetime(params[:until])

        if parsed_since.present? || parsed_until.present?
          since_time = (parsed_since || DEFAULT_RANGE_DAYS.days.ago).beginning_of_day
          until_time = (parsed_until || Time.current).end_of_day
          if since_time > until_time
            since_time, until_time = until_time.beginning_of_day, since_time.end_of_day
          end
          since_time..until_time
        else
          DEFAULT_RANGE_DAYS.days.ago.beginning_of_day..Time.current.end_of_day
        end
      end
    end

    # Período imediatamente anterior, com o mesmo número de dias (comparação "vs. período anterior").
    def previous_time_range
      @previous_time_range ||= begin
        days = (time_range.end.to_date - time_range.begin.to_date).to_i + 1
        (time_range.begin - days.days)..(time_range.begin - 0.000001.seconds)
      end
    end

    def local_dates(range = time_range)
      (range.begin.to_date..range.end.to_date).to_a
    end

    def applied_filters
      {
        pipeline_id: pipeline_id,
        team_id: team_id,
        inbox_id: inbox_id,
        user_id: user_id,
        since: time_range.begin.to_i,
        until: time_range.end.to_i
      }.compact
    end

    def conversation_scope(base_scope = nil, apply_time_range: true)
      scope = (base_scope || Conversation.all)
      # Conversas importadas (histórico do WhatsApp) levam a data da importação: não são conversas novas.
      scope = scope.where(source: Conversation.sources[:live])
      scope = scope.where(created_at: time_range) if apply_time_range
      scope = scope.where(team_id: team_id) if team_id.present?
      scope = scope.where(inbox_id: inbox_id) if inbox_id.present?
      scope = scope.where(assignee_id: user_id) if user_id.present?
      scope = scope.joins(:pipeline_items).where(pipeline_items: { pipeline_id: pipeline_id }).distinct if pipeline_id.present?
      scope
    end

    def reporting_events_scope(base_scope = nil)
      scope = (base_scope || ReportingEvent.all).where(created_at: time_range)
      scope = scope.where(inbox_id: inbox_id) if inbox_id.present?
      scope = scope.where(user_id: user_id) if user_id.present?
      scope = scope.joins(:conversation).where(conversations: { team_id: team_id }) if team_id.present?

      if pipeline_id.present?
        scope = scope.joins(conversation: :pipeline_items).where(pipeline_items: { pipeline_id: pipeline_id })
      end

      # Nunca usar DISTINCT aqui: AVG(DISTINCT value) média só os valores diferentes e distorce o tempo médio.
      deduped_ids = scope.unscope(:select, :order).reselect(:id).distinct
      (base_scope || ReportingEvent.all).where(id: deduped_ids)
    end

    # Negócios sem filtro de período (base do funil: hoje/ontem, período, etapas, responsáveis).
    # Equipe e canal vêm da conversa do negócio; usuário é o responsável do negócio.
    def funnel_items_scope(base_scope = nil, scope_pipeline: true)
      scope = (base_scope || PipelineItem.all)
      scope = scope.where(pipeline_id: pipeline_id) if scope_pipeline && pipeline_id.present?
      scope = scope.where(owner_id: user_id) if user_id.present?

      if team_id.present? || inbox_id.present?
        conversations = Conversation.all
        conversations = conversations.where(team_id: team_id) if team_id.present?
        conversations = conversations.where(inbox_id: inbox_id) if inbox_id.present?
        scope = scope.where(conversation_id: conversations.select(:id))
      end

      scope
    end

    def pipeline_items_scope(base_scope = nil)
      funnel_items_scope(base_scope).where(created_at: time_range)
    end

    # Atividades dos negócios filtrados; o recorte de datas fica a cargo de quem chama
    # (pendentes/atrasadas são o estado de agora, enviadas dependem de completed_at).
    def pipeline_tasks_scope(base_scope = nil)
      (base_scope || PipelineTask.all).where(pipeline_item_id: funnel_items_scope.select(:id))
    end

    def messages_scope(base_scope = nil)
      scope = (base_scope || Message.all).where(created_at: time_range)
      # Mensagens de conversas importadas (espelho do histórico do WhatsApp) não são atendimento do CRM.
      scope = scope.where(conversation_id: Conversation.where(source: Conversation.sources[:live]).select(:id))
      scope = scope.where(inbox_id: inbox_id) if inbox_id.present?
      joins_applied = false

      if team_id.present? || pipeline_id.present? || user_id.present?
        scope = scope.joins(:conversation)
        joins_applied = true
        scope = scope.where(conversations: { team_id: team_id }) if team_id.present?
        scope = scope.where(conversations: { assignee_id: user_id }) if user_id.present?
      end

      if pipeline_id.present?
        scope = scope.joins(conversation: :pipeline_items).where(pipeline_items: { pipeline_id: pipeline_id })
        joins_applied = true
      end

      return scope unless joins_applied

      # Avoid DISTINCT messages.* on json/jsonb columns (PostgreSQL has no equality operator for json)
      deduped_ids = scope.unscope(:select, :order).reselect(:id).distinct
      (base_scope || Message.all).where(id: deduped_ids)
    end

    def csat_scope(base_scope = nil)
      scope = (base_scope || CsatSurveyResponse.all).where(created_at: time_range)
      scope = scope.where(assigned_agent_id: user_id) if user_id.present?
      joins_applied = false

      if team_id.present? || inbox_id.present? || pipeline_id.present?
        scope = scope.joins(:conversation)
        joins_applied = true
        scope = scope.where(conversations: { team_id: team_id }) if team_id.present?
        scope = scope.where(conversations: { inbox_id: inbox_id }) if inbox_id.present?
      end

      if pipeline_id.present?
        scope = scope.joins(conversation: :pipeline_items).where(pipeline_items: { pipeline_id: pipeline_id })
        joins_applied = true
      end

      return scope unless joins_applied

      deduped_ids = scope.unscope(:select, :order).reselect(:id).distinct
      (base_scope || CsatSurveyResponse.all).where(id: deduped_ids)
    end

    private

    def pipeline_id
      params[:pipeline_id].presence
    end

    def team_id
      params[:team_id].presence
    end

    def inbox_id
      params[:inbox_id].presence
    end

    def user_id
      params[:user_id].presence
    end

    def parse_datetime(value)
      return if value.blank?

      if value.to_s.match?(/\A\d+\z/)
        Time.zone.at(value.to_i)
      else
        Time.zone.parse(value.to_s)
      end
    rescue ArgumentError, TypeError
      nil
    end
  end
end
