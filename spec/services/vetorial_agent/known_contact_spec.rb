require 'rails_helper'

RSpec.describe 'Vetorial known contacts and new-contact eligibility' do
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001', provider_connection: { connection: 'open' },
      provider_config: { instance_name: 'synthetic-aud', existing_instance_attached: true, attachment_state: 'active',
                         attachment_token: 'synthetic-token', attachment_started_at: 100 })
  end
  let(:box) { Inbox.create!(name: 'Synthetic aud', channel: channel, enable_auto_assignment: false) }
  let(:since) { 1.hour.ago.to_i }
  let(:deployment) { VetorialAgent::Deployment.create!(agent_bot: AgentBot.create!(name: 'Aud'), slug: 'aud-k', control_source: 'crm') }
  let(:payload) do
    data = JSON.parse(File.read(Rails.root.join('spec/fixtures/vetorial_agent/snapshot.json')))['payload'].deep_dup
    data['deployment_id'] = deployment.id
    data['binding']['inbox_ids'] = [box.id]
    data['activation'].merge!('atendimento' => 'all', 'analista' => 'all', 'allowlist' => ['+5521900000000'],
                              'new_contacts_since' => since)
    data
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow(ActionCableListener.instance).to receive(:message_created)
    revision = deployment.revisions.create!(number: 1, status: 'published', payload: payload, sha256: VetorialAgent::Snapshot.digest(payload))
    deployment.update!(active_revision: revision)
  end

  def conversation_for(phone)
    contact = Contact.new(name: 'Sintético', phone_number: phone)
    contact.passive_observation = true
    contact.skip_default_pipeline_assignment = true
    contact.save!
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: phone.delete_prefix('+'))
    Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, source: :imported, status: :open)
  end

  def eligible(conversation, role = 'atendimento')
    deployment.eligible?(conversation, role)
  end

  it 'treats Brazilian numbers with and without the ninth digit as the same person' do
    expect(VetorialAgent::KnownContact.key('+5547992758951')).to eq(VetorialAgent::KnownContact.key('+554792758951'))
    expect(VetorialAgent::KnownContact.key('+15550000002')).to eq('15550000002')
  end

  it 'imports idempotently and ignores junk' do
    expect(VetorialAgent::KnownContact.import(deployment, ['+5547992758951', '554792758951', 'abc', ''])).to eq(1)
    expect(VetorialAgent::KnownContact.import(deployment, ['+5547992758951'])).to eq(0)
  end

  it 'excludes a known number in either format, for both roles' do
    VetorialAgent::KnownContact.import(deployment, ['554788887777'])
    old = conversation_for('+5547988887777')
    expect(eligible(old)).to be false
    expect(eligible(old, 'analista')).to be false
  end

  it 'excludes a contact who already had messages before the rule was turned on' do
    old = conversation_for('+5547977776666')
    old.messages.create!(inbox: box, sender: old.contact, source: :imported, message_type: :incoming, content: 'antigo',
                         created_at: 2.days.ago)
    expect(eligible(old)).to be false
  end

  it 'accepts a new contact and the pilot list' do
    fresh = conversation_for('+5547966665555')
    fresh.messages.create!(inbox: box, sender: fresh.contact, source: :imported, message_type: :incoming, content: 'Oi')
    expect(eligible(fresh)).to be true
    VetorialAgent::KnownContact.import(deployment, ['+5521900000000'])
    expect(eligible(conversation_for('+5521900000000'))).to be true
  end
end
