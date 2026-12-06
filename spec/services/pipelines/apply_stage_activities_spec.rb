# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/pipeline_activity_helpers'

RSpec.describe Pipelines::ApplyStageActivities do
  let(:activities) do
    [{ 'title' => 'Pré-qualificação', 'task_type' => 'call', 'priority' => 'high', 'due_in_hours' => 2 },
     { 'title' => 'Enviar boas-vindas', 'task_type' => 'follow_up', 'priority' => 'medium', 'due_in_hours' => 0 },
     { 'title' => '  ' }]
  end

  it 'creates the stage activities when a deal is created in the stage' do
    user, pipeline, stage = build_pipeline_context(default_activities: activities)
    item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Lead')

    titles = item.tasks.order(:created_at).pluck(:title)
    expect(titles).to contain_exactly('Pré-qualificação', 'Enviar boas-vindas')
    task = item.tasks.find_by(title: 'Pré-qualificação')
    expect(task).to have_attributes(task_type: 'call', priority: 'high', assigned_to_id: user.id)
    expect(task.due_date).to be_within(1.minute).of(2.hours.from_now)
  end

  it 'creates the activities of the new stage on a move, once per stage' do
    user, pipeline, first = build_pipeline_context
    second = PipelineStage.create!(pipeline: pipeline, name: 'Qualificado', position: 2, default_activities: activities)
    item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: first, owner: user, title: 'Lead')
    expect(item.tasks.count).to eq(0)

    item.update!(pipeline_stage: second)
    expect(item.tasks.count).to eq(2)

    item.update!(pipeline_stage: first)
    item.update!(pipeline_stage: second)
    expect(item.tasks.count).to eq(2)
  end

  it 'does nothing for closed deals' do
    user, pipeline, stage = build_pipeline_context(default_activities: activities)
    item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Lead')
    item.tasks.destroy_all
    item.update_columns(deal_status: 'won', completed_at: Time.current)
    expect(described_class.call(item.reload)).to eq([])
  end
end
