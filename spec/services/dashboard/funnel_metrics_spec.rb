# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/pipeline_activity_helpers'

RSpec.describe Dashboard::FunnelMetrics do
  it 'counts leads that arrived today and yesterday, independent of the filter period' do
    user, pipeline, stage = build_pipeline_context
    today = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Hoje')
    old = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Ontem')
    old.update_columns(created_at: Time.zone.yesterday.in_time_zone.change(hour: 12))
    old_one = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Antigo')
    old_one.update_columns(created_at: 40.days.ago)

    filters = Dashboard::FiltersBuilder.new(params: ActionController::Parameters.new(pipeline_id: pipeline.id))
    result = described_class.new(filters: filters).call

    expect(result[:today][:count]).to eq(1)
    expect(result[:yesterday][:count]).to eq(1)
    expect(result[:daily].first[:date]).to eq(Time.zone.today.iso8601)
    expect(result[:daily].first[:total]).to eq(1)
    expect(today).to be_persisted
  end

  it 'reports won/lost and follow-up counts' do
    user, pipeline, stage = build_pipeline_context
    won = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Ganho', value: 100)
    won.update_columns(deal_status: 'won', completed_at: Time.current)
    flagged = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Parado')
    flagged.update_columns(follow_up_flagged_at: Time.current)

    filters = Dashboard::FiltersBuilder.new(params: ActionController::Parameters.new(pipeline_id: pipeline.id))
    result = described_class.new(filters: filters).call

    expect(result[:period]).to include(won: 1, lost: 0, won_value: 100.0, conversion_rate: 100.0)
    expect(result[:needs_follow_up]).to eq(1)
    expect(result[:stages].first).to include(name: 'Novo Lead')
  end
end
