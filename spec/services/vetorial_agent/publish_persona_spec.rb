require 'rails_helper'

RSpec.describe 'Vetorial persona publication' do
  let(:bot) { AgentBot.create!(name: 'Ricardo IA', outgoing_url: 'http://agent.invalid') }
  let(:deployment) { VetorialAgent::Deployment.create!(agent_bot: bot, slug: 'persona', control_source: 'crm') }
  let(:schema) { { 'type' => 'object', 'required' => ['resumo'], 'properties' => { 'resumo' => { 'type' => 'string' } } } }
  let(:contract) { { 'actions' => {}, 'output_schema' => { 'type' => 'object' } } }

  before do
    data = JSON.parse(File.read(Rails.root.join('spec/fixtures/vetorial_agent/snapshot.json')))['payload'].merge('deployment_id' => deployment.id)
    revision = deployment.revisions.create!(number: 1, status: 'published', payload: data, sha256: VetorialAgent::Snapshot.digest(data))
    deployment.update!(active_revision: revision)
    deployment.profiles.create!(role: 'atendimento', name: 'Ricardo IA')
    deployment.profiles.create!(role: 'analista', name: 'Analista do pipeline')
  end

  def publish
    VetorialAgent::PublishPersona.call(deployment, name: 'Verônica', version: '2.0', prompt: 'Você é a Verônica.',
                                                   contract: contract, analyst_prompt: 'Analise.', analyst_schema: schema)
  end

  it 'publishes a new revision, renames, keeps activation and binding, and is idempotent' do
    before = deployment.payload.deep_dup
    publish
    payload = deployment.reload.payload
    expect(payload.slice('activation', 'binding')).to eq(before.slice('activation', 'binding'))
    expect(payload.dig('roles', 'atendimento', 'prompt')).to eq('Você é a Verônica.')
    expect(payload.dig('roles', 'analista', 'output_schema')).to eq(schema)
    expect(deployment.profiles.find_by!(role: 'atendimento').name).to eq('Verônica')
    expect(bot.reload.name).to eq('Verônica')
    expect { publish }.not_to(change { deployment.revisions.count })
    expect(deployment.revisions.find_by!(number: 1).payload).to eq(before)
  end
end
