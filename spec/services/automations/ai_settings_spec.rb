# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automation, 'ai_takeover' do
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000009',
                              provider_config: { 'instance_name' => 'ai', 'existing_instance_attached' => true,
                                                 'attachment_state' => 'active', 'attached_instance_id' => 'x' })
  end
  let(:inbox) { Inbox.create!(name: 'AI WA', channel: channel, enable_auto_assignment: false) }
  let(:reminders) { [{ 'after_seconds' => 120, 'text' => 'Oi, {nome}! {pergunta}' }] }
  let(:ai) { { 'closing_text' => 'Obrigado' } }

  before { allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config) }

  def build(settings)
    described_class.new(name: 'A', inbox: inbox, trigger: { 'kind' => 'ad' }, typebot_public_id: 't', settings: settings)
  end

  it 'is nil when not configured' do
    expect(build({}).ai_takeover).to be_nil
  end

  it 'stamps since on the server and ignores the one received' do
    automation = build('reminders' => reminders, 'ai_takeover' => ai.merge('since' => '2020-01-01T00:00:00Z'))
    automation.save!
    since = Time.iso8601(automation.ai_takeover['since'])
    expect(since).to be_within(5.seconds).of(Time.current)
    expect(automation.ai_takeover.values_at('quiet_start', 'quiet_end')).to eq([21, 8])
  end

  it 'keeps since on later saves and renews it after being switched off' do
    automation = build('reminders' => reminders, 'ai_takeover' => ai)
    travel_to(2.days.ago) { automation.save! }
    first = automation.ai_takeover['since']
    automation.update!(settings: { 'reminders' => reminders, 'ai_takeover' => ai.merge('instructions' => 'x') })
    expect(automation.ai_takeover['since']).to eq(first)
    automation.update!(settings: { 'reminders' => reminders })
    automation.update!(settings: { 'reminders' => reminders, 'ai_takeover' => ai })
    expect(automation.ai_takeover['since']).not_to eq(first)
  end

  it 'gives no since copied from another automation' do
    copy = build('reminders' => reminders, 'ai_takeover' => ai.merge('since' => '2020-01-01T00:00:00Z'))
    copy.save!
    expect(copy.ai_takeover['since']).not_to start_with('2020')
  end

  it 'requires reminders, a closing text and a WhatsApp inbox' do
    expect(build('ai_takeover' => ai)).not_to be_valid
    expect(build('reminders' => reminders, 'ai_takeover' => { 'closing_text' => ' ' })).not_to be_valid
    expect(build('reminders' => reminders, 'ai_takeover' => 'yes')).not_to be_valid
    expect(build('reminders' => reminders, 'ai_takeover' => ai.merge('other' => 1))).not_to be_valid
    expect(build('reminders' => reminders, 'ai_takeover' => ai.merge('quiet_start' => 24))).not_to be_valid
    instagram = Inbox.new(name: 'IG', channel: Channel::Instagram.new)
    automation = build('reminders' => reminders, 'ai_takeover' => ai)
    automation.inbox = instagram
    expect(automation).not_to be_valid
  end

  it 'applies only to sessions created after since' do
    automation = build('reminders' => reminders, 'ai_takeover' => ai)
    automation.save!
    expect(automation.ai_session?(AutomationSession.new(created_at: Time.current + 1))).to be(true)
    expect(automation.ai_session?(AutomationSession.new(created_at: 1.hour.ago))).to be(false)
    expect(build({}).ai_session?(AutomationSession.new(created_at: Time.current))).to be(false)
  end
end
