require 'rails_helper'
require Rails.root.join('spec/support/vetorial_agent_rig')

RSpec.describe VetorialAgent::Funnel do
  include VetorialAgentRig

  def slug
    described_class.new(contact, VetorialAgent::PipelineCard.new(conversation).items.to_a).slug
  end

  def profile(origin, answers = 'Sou médico(a) e atendo regularmente')
    contact.update_columns(custom_attributes: { 'origem_captacao' => origin, 'perfil_declarado' => answers }.compact)
  end

  it 'has no funnel for someone who came on their own' do
    expect(slug).to be_nil
  end

  it 'recognises a selected AMH lead' do
    profile('lp-amh · amh-na-pratica-ginecologica')
    expect(slug).to eq('amh-social-selling')
  end

  it 'does not treat a download without qualifying answers as selected' do
    profile('lp-amh · amh-na-pratica-ginecologica', nil)
    expect(slug).to be_nil
  end

  it 'does not treat non-qualifying answers as selected' do
    profile('lp-amh · amh-na-pratica-ginecologica', 'Sou estudante de medicina')
    expect(slug).to be_nil
  end

  it 'lets the team turn the funnel off or on per card' do
    profile('lp-amh · amh-na-pratica-ginecologica')
    pipeline.add_conversation(conversation, pipeline.pipeline_stages.first)
    VetorialAgent::PipelineCard.new(conversation).items.first.update_columns(custom_fields: { 'funil' => 'nenhum' })
    expect(slug).to be_nil
  end
end
