# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::InstagramSelection do
  before { allow_any_instance_of(Channel::Instagram).to receive(:subscribe) }

  let(:channel) { Channel::Instagram.new(instagram_id: '1784', access_token: 'tok', expires_at: 1.day.from_now) }
  let(:inbox) { Inbox.new(name: 'Synthetic IG', channel: channel, enable_auto_assignment: false).tap { _1.save!(validate: false) } }
  let(:contact) { Contact.create!(name: 'Synthetic contact') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: 'ig-user-1') }
  let!(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:payload) { "aut-#{'a' * 24}-0" }
  let(:postback) do
    { sender: { id: 'ig-user-1' }, recipient: { id: '1784' }, timestamp: 1,
      postback: { mid: 'mid-9', title: 'Sim', payload: payload } }.with_indifferent_access
  end

  before { allow(Automations::Gatekeeper).to receive(:observe) }

  it 'postback_with_an_aut_payload_creates_an_incoming_message_and_advances' do
    expect(described_class.call(postback, channel)).to be(true)
    message = conversation.messages.find_by(source_id: 'mid-9')
    expect(message).to be_incoming
    expect(message.content).to eq('Sim')
    expect(Automations::Gatekeeper).to have_received(:observe).with(message, selection: payload)
  end

  it 'postback_with_another_payload_is_still_skipped' do
    other = postback.deep_merge(postback: { payload: 'amh-123' })
    expect(described_class.call(other, channel)).to be(false)
    expect(conversation.messages.count).to eq(0)
  end

  it 'quick_reply_payload_is_read_when_present' do
    quick = { sender: { id: 'ig-user-1' }, recipient: { id: '1784' },
              message: { mid: 'mid-10', text: 'Não', quick_reply: { payload: payload } } }.with_indifferent_access
    expect(described_class.call(quick, channel)).to be(true)
    expect(conversation.messages.find_by(source_id: 'mid-10').content).to eq('Não')
  end

  it 'a_repeated_postback_is_not_processed_twice' do
    2.times { described_class.call(postback, channel) }
    expect(Automations::Gatekeeper).to have_received(:observe).once
  end

  it 'an_unknown_sender_is_swallowed_without_a_message' do
    unknown = postback.deep_merge(sender: { id: 'nobody' })
    expect(described_class.call(unknown, channel)).to be(true)
    expect(Automations::Gatekeeper).not_to have_received(:observe)
  end
end
