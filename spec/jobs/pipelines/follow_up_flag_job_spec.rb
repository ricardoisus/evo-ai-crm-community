# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/pipeline_activity_helpers'

RSpec.describe Pipelines::FollowUpFlagJob do
  let!(:ctx) { build_pipeline_context }
  let(:user) { ctx[0] }
  let(:pipeline) { ctx[1] }
  let(:stage) { ctx[2] }

  def new_item(entered_at:)
    PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: 'Lead', entered_at: entered_at)
  end

  it 'flags open deals without interaction for longer than the pipeline window' do
    stale = new_item(entered_at: 20.hours.ago)
    fresh = new_item(entered_at: 1.hour.ago)
    stale.update_columns(created_at: 20.hours.ago)
    fresh.update_columns(created_at: 1.hour.ago)

    described_class.perform_now

    expect(stale.reload.follow_up_flagged_at).to be_present
    expect(fresh.reload.follow_up_flagged_at).to be_nil
  end

  it 'respects the pipeline follow_up_hours and the enabled switch' do
    item = new_item(entered_at: 20.hours.ago)
    item.update_columns(created_at: 20.hours.ago)
    pipeline.update!(follow_up_hours: 48)
    described_class.perform_now
    expect(item.reload.follow_up_flagged_at).to be_nil

    pipeline.update!(follow_up_hours: 18, follow_up_enabled: false)
    described_class.perform_now
    expect(item.reload.follow_up_flagged_at).to be_nil
  end

  it 'clears the flag when the deal is closed' do
    item = new_item(entered_at: 20.hours.ago)
    item.update_columns(created_at: 20.hours.ago, follow_up_flagged_at: 1.hour.ago, deal_status: 'won', completed_at: Time.current)
    described_class.perform_now
    expect(item.reload.follow_up_flagged_at).to be_nil
  end
end
