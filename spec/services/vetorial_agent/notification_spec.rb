require 'rails_helper'
require Rails.root.join('spec/support/vetorial_agent_rig')

RSpec.describe 'Vetorial alerts to the team' do
  include VetorialAgentRig

  let(:transport) { instance_double(VetorialAgent::Transport, send_text: 'provider-id') }

  before { allow(VetorialAgent::Transport).to receive(:new).and_return(transport) }

  def alerts
    VetorialAgent::Command.where(kind: 'notify')
  end

  it 'alerts once on handoff with name, phone, reason and link' do
    version = VetorialAgent::State.find_by!(conversation: conversation).version
    2.times { run_command('handoff', version: version, note: 'Pergunta que não sei responder') }
    expect(alerts.count).to eq(1)
    perform_enqueued_jobs(only: VetorialAgent::NotifyJob)
    expect(transport).to have_received(:send_text).once.with(
      a_string_including('Lead sintético', '+15550000002', 'Pergunta que não sei responder',
                         "https://crm.example.invalid/conversations/#{conversation.id}"),
      to: '+15550000009'
    )
    perform_enqueued_jobs(only: VetorialAgent::NotifyJob)
    VetorialAgent::NotifyJob.perform_now(alerts.sole.id)
    expect(transport).to have_received(:send_text).once
    expect(alerts.sole.status).to eq('sent')
  end

  it 'stays quiet on a silent close' do
    run_command('silent', note: 'spam')
    expect(alerts).to be_empty
  end

  it 'leaves a visible note and does not retry when the provider fails' do
    allow(transport).to receive(:send_text).and_raise('provider_uncertain')
    run_command('handoff', note: 'Travei')
    perform_enqueued_jobs(only: VetorialAgent::NotifyJob)
    expect(alerts.sole.status).to eq('failed')
    expect(conversation.messages.where(private: true).pluck(:content).join).to include('Aviso não enviado')
    expect(VetorialAgent::State.find_by!(conversation: conversation)).to be_paused
  end

  it 'alerts when a reply is left uncertain' do
    run_command('send', text: 'Resposta')
    VetorialAgent::Command.find_by!(kind: 'send').update!(status: 'sending', updated_at: 5.minutes.ago)
    VetorialAgent::DispatchJob.perform_now
    expect(alerts.count).to eq(1)
  end

  context 'without a notify number' do
    let(:extra_activation) { {} }

    it 'does nothing' do
      run_command('handoff', note: 'Travei')
      expect(alerts).to be_empty
    end
  end
end
