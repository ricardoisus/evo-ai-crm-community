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

  describe 'follow-up activity' do
    def stale_item
      item = new_item(entered_at: 20.hours.ago)
      item.update_columns(created_at: 20.hours.ago)
      item
    end

    it 'creates one pending follow-up task for the owner when the deal is flagged' do
      item = stale_item

      expect { described_class.perform_now }.to change { item.tasks.task_type_follow_up.count }.by(1)
      task = item.tasks.task_type_follow_up.last
      expect(task).to have_attributes(status: 'pending', assigned_to_id: user.id, title: Pipelines::CreateFollowUpActivity::TITLE)
      expect(task.metadata).to include('source' => 'follow_up_flag', 'stage_id' => stage.id)

      expect { described_class.perform_now }.not_to(change { item.tasks.count })
    end

    it 'does not flag nor create tasks in stages with follow-up turned off' do
      stage.update!(follow_up_enabled: false)
      item = stale_item
      item.update_columns(follow_up_flagged_at: 1.hour.ago)

      expect { described_class.perform_now }.not_to(change { item.tasks.count })
      expect(item.reload.follow_up_flagged_at).to be_nil
    end

    it 'completing the follow-up task clears the flag and restarts the clock' do
      item = stale_item
      described_class.perform_now
      expect(item.reload.follow_up_flagged_at).to be_present

      item.tasks.task_type_follow_up.last.mark_as_completed(user)
      item.reload
      expect(item.follow_up_flagged_at).to be_nil
      expect(item.follow_up_completed_at).to be_present

      described_class.perform_now
      expect(item.reload.follow_up_flagged_at).to be_nil

      item.update_columns(follow_up_completed_at: 19.hours.ago)
      expect { described_class.perform_now }.to change { item.tasks.task_type_follow_up.count }.by(1)
      expect(item.reload.follow_up_flagged_at).to be_present
    end

    it 'does not clear the flag when a non follow-up task is completed' do
      item = stale_item
      described_class.perform_now
      call = item.tasks.create!(title: 'Ligar', task_type: :call, created_by: user)
      call.mark_as_completed(user)
      expect(item.reload.follow_up_flagged_at).to be_present
    end

    it 'backfills the activity for deals flagged before the activity existed, only once' do
      item = stale_item
      item.update_columns(follow_up_flagged_at: 3.hours.ago)

      expect { described_class.perform_now }.to change { item.tasks.task_type_follow_up.count }.by(1)
      item.tasks.task_type_follow_up.last.mark_as_cancelled(user)
      expect { described_class.perform_now }.not_to(change { item.tasks.count })
    end
  end
end
