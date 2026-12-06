# frozen_string_literal: true

module PipelineActivityHelpers
  def build_pipeline_context(stage_attrs = {})
    user = User.create!(email: "u#{SecureRandom.hex(3)}@example.com", name: 'Owner')
    pipeline = Pipeline.create!(name: "P #{SecureRandom.hex(3)}", pipeline_type: Pipeline::VALID_TYPES.first, created_by: user)
    stage = PipelineStage.create!({ pipeline: pipeline, name: 'Novo Lead', position: 1 }.merge(stage_attrs))
    [user, pipeline, stage]
  end
end

RSpec.configure { |c| c.include PipelineActivityHelpers }
