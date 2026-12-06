# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/dashboard_helpers'

RSpec.describe Dashboard::CustomerDashboardService do
  def run(params = {})
    Dashboard::Zone.use { described_class.new(params: ActionController::Parameters.new(params)).call }
  end

  let(:range) { { since: '2026-12-01', until: '2026-12-03' } }

  it 'excludes imported (history mirror) conversations from conversation metrics' do
    build_conversation(source: :live, created_at: sp_time('2026-12-02 10:00'))
    build_conversation(source: :imported, created_at: sp_time('2026-12-02 11:00'))

    data = run(range)

    expect(data[:stats][:total_conversations]).to eq(1)
    expect(data[:trends][:conversations_daily].map { |row| row[:value] }).to eq([0, 1, 0])
  end

  it 'buckets conversations per day and hour in São Paulo time' do
    build_conversation(created_at: sp_time('2026-12-02 22:30')) # 01:30 UTC do dia 03

    data = run(range)

    expect(data[:trends][:conversations_daily].to_h { |row| [row[:date], row[:value]] }).to include('2026-12-02' => 1, '2026-12-03' => 0)
    cell = data[:trends][:operation_heatmap][:cells].find { |c| c[:conversations] == 1 }
    expect(cell).to include(date: '2026-12-02', hour: 22)
    expect(data[:trends][:operation_heatmap][:timezone]).to eq('America/Sao_Paulo')
  end

  it 'averages first response time over all events (not only distinct values)' do
    conversation = build_conversation(created_at: sp_time('2026-12-02 09:00'))
    [10, 10, 10, 40].each do |value|
      event = ReportingEvent.create!(name: 'first_response', value: value, conversation_id: conversation.id, inbox_id: conversation.inbox_id)
      event.update_columns(created_at: sp_time('2026-12-02 10:00'))
    end

    data = run(range)

    expect(data[:stats][:avg_first_response_time_seconds]).to eq(17.5)
    expect(data[:trends][:response_time_daily].find { |row| row[:date] == '2026-12-02' }[:value]).to eq(17.5)
    expect(data[:trends][:response_time_daily].find { |row| row[:date] == '2026-12-01' }[:value]).to be_nil
  end

  it 'applies the pipeline filter to conversations without duplicating them' do
    user = User.create!(email: "u#{SecureRandom.hex(3)}@example.com", name: 'Dono')
    pipeline = Pipeline.create!(name: "P #{SecureRandom.hex(3)}", pipeline_type: Pipeline::VALID_TYPES.first, created_by: user)
    stage = PipelineStage.create!(pipeline: pipeline, name: 'Novo', position: 1)
    conversation = build_conversation(created_at: sp_time('2026-12-02 10:00'))
    PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Com conversa', conversation: conversation)
    build_conversation(created_at: sp_time('2026-12-02 11:00')) # fora do funil

    data = run(range.merge(pipeline_id: pipeline.id))

    expect(data[:stats][:total_conversations]).to eq(1)
  end

  describe 'follow-ups' do
    it 'counts sent by completion date and pending/overdue as of now' do
      user = User.create!(email: "u#{SecureRandom.hex(3)}@example.com", name: 'Dono')
      pipeline = Pipeline.create!(name: "P #{SecureRandom.hex(3)}", pipeline_type: Pipeline::VALID_TYPES.first, created_by: user)
      stage = PipelineStage.create!(pipeline: pipeline, name: 'Novo', position: 1)
      item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'N')
      base = { pipeline_item: item, title: 'Follow', task_type: PipelineTask.task_types[:follow_up], created_by: user, assigned_to: user }
      done = PipelineTask.create!(base.merge(due_date: sp_time('2026-12-02 10:00')))
      done.update_columns(status: PipelineTask.statuses[:completed], completed_at: sp_time('2026-12-02 10:00'), created_at: sp_time('2026-11-20 10:00'))
      late = PipelineTask.create!(base.merge(due_date: 2.days.from_now))
      late.update_columns(due_date: 2.days.ago)
      PipelineTask.create!(base.merge(due_date: 2.days.from_now))

      data = run(range)

      expect(data[:follow_ups]).to eq(sent: 1, pending: 1, overdue: 1)
    end
  end
end
