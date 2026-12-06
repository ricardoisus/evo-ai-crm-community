# frozen_string_literal: true

class Api::V1::DashboardController < Api::V1::BaseController
  require_permissions({
    customer: 'dashboard.read',
    stage_flow: 'dashboard.read',
    stage_flow_items: 'dashboard.read'
  })

  around_action :use_dashboard_zone

  def customer
    dashboard_data = Dashboard::CustomerDashboardService.new(
      params: dashboard_params
    ).call

    success_response(
      data: dashboard_data,
      message: 'Customer dashboard data retrieved successfully'
    )
  end

  # Avanço por etapa, por dia (negócios que entraram em cada etapa do funil).
  def stage_flow
    success_response(
      data: Dashboard::StageFlow.new(filters: dashboard_filters).call,
      message: 'Stage flow retrieved successfully'
    )
  end

  # Negócios de uma célula (etapa x dia) da matriz de avanço.
  def stage_flow_items
    flow = Dashboard::StageFlow.new(filters: dashboard_filters)

    success_response(
      data: { items: flow.items_for(stage_id: params[:stage_id], date: params[:date]) },
      message: 'Stage flow items retrieved successfully'
    )
  end

  private

  def use_dashboard_zone(&)
    Dashboard::Zone.use(&)
  end

  def dashboard_filters
    Dashboard::FiltersBuilder.new(params: dashboard_params)
  end

  def dashboard_params
    params.permit(:pipeline_id, :team_id, :inbox_id, :user_id, :since, :until)
  end
end
