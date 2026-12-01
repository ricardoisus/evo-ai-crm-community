require 'rails_helper'

RSpec.describe 'Vetorial new-contacts audience and notify number', type: :request do
  let(:user) { User.create!(name: 'Synthetic audience', email: "aud-#{SecureRandom.hex(4)}@example.invalid") }
  let(:deployment) { VetorialAgent::Deployment.create!(agent_bot: AgentBot.create!(name: 'Aud'), slug: 'aud', control_source: 'crm') }
  let(:payload) { JSON.parse(File.read(Rails.root.join('spec/fixtures/vetorial_agent/snapshot.json')))['payload'].merge('deployment_id' => deployment.id) }
  let!(:profile) do
    revision = deployment.revisions.create!(number: 1, status: 'published', payload: payload, sha256: VetorialAgent::Snapshot.digest(payload))
    deployment.update!(active_revision: revision)
    deployment.profiles.create!(role: 'atendimento', name: 'Aud')
  end

  before do
    allow_any_instance_of(Api::V1::BaseController).to receive(:authenticate_request!) { Current.user = user }
    allow_any_instance_of(Api::V1::BaseController).to receive(:has_user_permission?).and_return(true)
    allow(user).to receive(:administrator?).and_return(true)
    allow(user).to receive(:assigned_inboxes).and_return(double(pluck: payload['binding']['inbox_ids']))
  end
  after { Current.reset }

  def apply(**params)
    put "/api/v1/vetorial_agents/#{profile.id}/activation", params: { mode: 'pilot' }.merge(params),
      headers: { 'If-Match' => deployment.reload.lock_version.to_s, 'Idempotency-Key' => SecureRandom.hex(12) }, as: :json
    response.status
  end

  def activation
    deployment.reload.payload['activation']
  end

  it 'keeps the existing revision valid without the optional fields' do
    expect(VetorialAgent::Snapshot.validate!(payload)).to be true
    expect(VetorialAgent::Snapshot.validate!(payload.deep_dup.tap do |p|
      p['activation'].merge!('new_contacts_since' => 1_800_000_000, 'notify_number' => '+15550000009')
    end)).to be true
  end

  it 'refuses new-contacts-only while no known contact was imported' do
    expect(apply(new_contacts_only: true)).to eq(422)
    expect(activation).not_to have_key('new_contacts_since')
  end

  it 'stamps the moment once, preserves it and removes it when turned off' do
    VetorialAgent::KnownContact.import(deployment, ['+15550000077'])
    expect(apply(new_contacts_only: true)).to eq(200)
    since = activation['new_contacts_since']
    expect(since).to be_within(5).of(Time.current.to_i)
    travel_to(1.hour.from_now) { expect(apply(new_contacts_only: true)).to eq(200) }
    expect(activation['new_contacts_since']).to eq(since)
    expect(apply).to eq(200)
    expect(activation['new_contacts_since']).to eq(since)
    expect(apply(new_contacts_only: false)).to eq(200)
    expect(activation).not_to have_key('new_contacts_since')
  end

  it 'stores the notify number as internal, rejects invalid ones and removes it when blank' do
    expect(apply(notify_number: '47 99999')).to eq(422)
    expect(apply(notify_number: '+15550000009')).to eq(200)
    expect(activation['notify_number']).to eq('+15550000009')
    expect(activation['internal_numbers']).to include('+15550000009')
    expect(apply(internal_numbers: ['+15550000001'])).to eq(200)
    expect(activation['internal_numbers']).to include('+15550000009', '+15550000001')
    expect(apply(notify_number: '')).to eq(200)
    expect(activation).not_to have_key('notify_number')
  end
end
