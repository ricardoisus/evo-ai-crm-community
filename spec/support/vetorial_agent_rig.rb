# Managed deployment with a synthetic attached inbox, for agent side-effect specs.
module VetorialAgentRig
  extend ActiveSupport::Concern

  included do
    include ActiveJob::TestHelper
    let(:channel) do
      Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001', provider_connection: { connection: 'open' },
        provider_config: { instance_name: 'synthetic-rig', existing_instance_attached: true, attachment_state: 'active',
                           attachment_token: 'synthetic-token', attachment_started_at: 100 })
    end
    let(:box) { Inbox.create!(name: 'Synthetic rig', channel: channel, enable_auto_assignment: false) }
    let(:bot) { AgentBot.create!(name: 'Verônica sintética', outgoing_url: 'http://agent.invalid') }
    let(:pipeline) do
      owner = User.create!(name: 'Rig owner', email: "rig-#{SecureRandom.hex(4)}@example.invalid")
      Pipeline.create!(name: "Rig #{SecureRandom.hex(3)}", pipeline_type: 'sales', created_by: owner).tap do |p|
        ['Novo Lead', 'Qualificação', 'Reunião agendada', 'Proposta enviada'].each_with_index do |name, index|
          p.pipeline_stages.create!(name: name, position: index + 1)
        end
      end
    end
    let(:extra_activation) { { 'notify_number' => '+15550000009' } }
    let(:deployment) { VetorialAgent::Deployment.create!(agent_bot: bot, slug: "rig-#{SecureRandom.hex(3)}", control_source: 'crm') }
    let(:contact) do
      c = Contact.new(name: 'Lead sintético', phone_number: '+15550000002')
      c.passive_observation = true
      c.skip_default_pipeline_assignment = true
      c.save!
      c
    end
    let(:conversation) do
      ci = ContactInbox.create!(inbox: box, contact: contact, source_id: '15550000002')
      Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, source: :imported, status: :open)
    end
    let(:revision) { deployment.active_revision }
    let(:fence) { { 'revision' => revision.number, 'policy_epoch' => deployment.policy_epoch, 'sha256' => revision.sha256 } }

    before do
      ActiveJob::Base.queue_adapter = :test
      allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
      allow(ActionCableListener.instance).to receive(:message_created)
      allow(ActionCableListener.instance).to receive(:message_updated)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:[]).with('VETORIAL_AGENT_SEND_ENABLED').and_return('true')
      allow(ENV).to receive(:fetch).with('VETORIAL_AGENT_BOT_ID').and_return(bot.id)
      allow(ENV).to receive(:fetch).with('VETORIAL_AGENT_PIPELINE_ID', nil).and_return(pipeline.id)
      allow(ENV).to receive(:fetch).with('FRONTEND_URL', anything).and_return('https://crm.example.invalid')

      data = JSON.parse(File.read(Rails.root.join('spec/fixtures/vetorial_agent/snapshot.json')))['payload'].deep_dup
      data['deployment_id'] = deployment.id
      data['binding'].merge!('agent_bot_id' => bot.id, 'inbox_ids' => [box.id], 'pipeline_id' => pipeline.id)
      data['activation']['allowlist'] = ['+15550000002']
      data['activation'].merge!(extra_activation)
      published = deployment.revisions.create!(number: 1, status: 'published', payload: data, sha256: VetorialAgent::Snapshot.digest(data))
      deployment.update!(active_revision: published)
      conversation.messages.create!(inbox: box, sender: contact, source: :imported, message_type: :incoming, content: 'Oi')
    end

    def run_command(kind, key: "rig-#{kind}", version: nil, **payload)
      version ||= VetorialAgent::State.find_by!(conversation: conversation).version
      VetorialAgent::Bridge.new(conversation)
                           .call({ 'key' => key, 'version' => version, 'kind' => kind }.merge(fence).merge(payload.deep_stringify_keys))
    end
  end
end
