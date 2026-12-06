require 'rails_helper'

RSpec.describe Automation, type: :model do
  let(:wa_channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000011',
                              provider_config: { 'instance_name' => 'Synthetic' })
  end
  let(:wa_inbox) { Inbox.create!(name: 'Synthetic WA', channel: wa_channel, enable_auto_assignment: false) }
  let(:ig_inbox) do
    channel = Channel::Instagram.new(access_token: 'synthetic', instagram_id: 'ig-synthetic', expires_at: 30.days.from_now)
    channel.save!(validate: false)
    Inbox.create!(name: 'Synthetic IG', channel: channel, enable_auto_assignment: false)
  end
  let(:contact) { Contact.create!(name: 'Synthetic contact', phone_number: '+15550000012') }
  let(:contact_inbox) { ContactInbox.create!(inbox: wa_inbox, contact: contact, source_id: '15550000012') }
  let(:conversation) { Conversation.create!(inbox: wa_inbox, contact: contact, contact_inbox: contact_inbox) }

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Instagram).to receive(:subscribe).and_return(true)
  end

  def build_automation(attrs = {})
    Automation.new({ name: 'Synthetic', client: 'synthetic', inbox: wa_inbox,
                          trigger: { 'kind' => 'first_message' }, typebot_public_id: 'typebot-1' }.merge(attrs))
  end

  def options(count, title: 'Opcao')
    Array.new(count) { |i| { 'id' => i.to_s, 'title' => "#{title} #{i}"[0, 20] } }
  end

  describe 'defaults' do
    it 'starts as draft with documented defaults' do
      automation = build_automation
      expect(automation).to have_attributes(status: 'draft', priority: 100, wait_seconds: 600,
                                            expiry_seconds: 86_400, ai_handoff: false, test_numbers: [])
    end
  end

  describe '#activate!' do
    it 'raises without typebot_public_id' do
      automation = build_automation(typebot_public_id: nil)
      automation.save!
      expect { automation.activate! }.to raise_error(ActiveRecord::RecordInvalid)
      expect(automation.reload.status).to eq('draft')
    end

    it 'raises without inbox' do
      automation = build_automation
      automation.save!
      automation.inbox = nil
      expect { automation.activate! }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'stores active status and activated_at' do
      now = Time.zone.parse('2026-12-06 10:00:00')
      automation = build_automation
      automation.save!
      automation.activate!(now)
      expect(automation.reload).to have_attributes(status: 'active', activated_at: now)
    end

    it 'rejects unknown action types' do
      automation = build_automation(actions: { 'qualificado' => [{ 'type' => 'explode' }] })
      automation.save!
      expect { automation.activate! }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'rejects move_to_stage without stage_id and add_labels without labels' do
      a = build_automation(actions: { 'qualificado' => [{ 'type' => 'move_to_stage' }] })
      a.save!
      expect { a.activate! }.to raise_error(ActiveRecord::RecordInvalid)
      a.actions = { 'qualificado' => [{ 'type' => 'add_labels', 'labels' => 'x' }] }
      expect { a.activate! }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'accepts all valid action shapes' do
      actions = { 'qualificado' => [{ 'type' => 'move_to_stage', 'stage_id' => 'abc' },
                                    { 'type' => 'add_labels', 'labels' => %w[a b] }, { 'type' => 'cra_qualified' }],
                  'nao_qualificado' => [{ 'type' => 'handoff_ai' }], 'humano' => [{ 'type' => 'handoff_human' }] }
      a = build_automation(actions: actions)
      a.save!
      expect { a.activate! }.not_to raise_error
    end
  end

  describe '#to_test! and #pause!' do
    it 'to_test! stores test status and activated_at' do
      a = build_automation
      a.save!
      a.to_test!
      expect(a.reload.status).to eq('test')
      expect(a.activated_at).to be_present
    end

    it 'pause! moves open sessions to human' do
      a = build_automation
      a.save!
      a.activate!
      session = AutomationSession.create!(conversation: conversation, automation: a, state: 'waiting',
                                          token: SecureRandom.hex(12), expires_at: 1.day.from_now)
      done = AutomationSession.create!(conversation: Conversation.create!(inbox: wa_inbox, contact: contact, contact_inbox: contact_inbox),
                                       automation: a, state: 'done', token: SecureRandom.hex(12), expires_at: 1.day.from_now)
      a.pause!
      expect(a.reload.status).to eq('paused')
      expect(session.reload.state).to eq('human')
      expect(done.reload.state).to eq('done')
    end
  end

  describe '#validate_options!' do
    it 'refuses 11 options on WhatsApp and accepts 10' do
      a = build_automation
      expect { a.validate_options!(options(11)) }.to raise_error(Automations::InvalidOptions)
      expect { a.validate_options!(options(10)) }.not_to raise_error
    end

    it 'refuses zero options' do
      expect { build_automation.validate_options!([]) }.to raise_error(Automations::InvalidOptions)
    end

    it 'accepts 11 on Instagram and refuses 31' do
      a = build_automation(inbox: ig_inbox)
      expect { a.validate_options!(options(11)) }.not_to raise_error
      expect { a.validate_options!(options(30)) }.not_to raise_error
      expect { a.validate_options!(options(31)) }.to raise_error(Automations::InvalidOptions)
    end

    it 'refuses titles above the limit for the channel and option count' do
      a = build_automation
      expect { a.validate_options!([{ 'title' => 'x' * 21 }, { 'title' => 'ok' }]) }.to raise_error(Automations::InvalidOptions)
      expect { a.validate_options!([{ 'title' => 'x' * 20 }, { 'title' => 'ok' }]) }.not_to raise_error
      many = options(4)
      many[0] = { 'title' => 'x' * 24 }
      expect { a.validate_options!(many) }.not_to raise_error
      many[0] = { 'title' => 'x' * 25 }
      expect { a.validate_options!(many) }.to raise_error(Automations::InvalidOptions)
    end
  end

  describe AutomationSession do
    it 'blocks a second open session on the same conversation' do
      a = build_automation
      a.save!
      attrs = { conversation: conversation, automation: a, token: SecureRandom.hex(12), expires_at: 1.day.from_now }
      described_class.create!(attrs.merge(state: 'pending'))
      expect { described_class.create!(attrs.merge(state: 'waiting', token: SecureRandom.hex(12))) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'allows a new open session once the previous one is done' do
      a = build_automation
      a.save!
      attrs = { conversation: conversation, automation: a, expires_at: 1.day.from_now }
      described_class.create!(attrs.merge(state: 'done', token: SecureRandom.hex(12)))
      expect { described_class.create!(attrs.merge(state: 'pending', token: SecureRandom.hex(12))) }.not_to raise_error
    end
  end
end
