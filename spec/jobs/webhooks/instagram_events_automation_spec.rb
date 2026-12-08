# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Webhooks::InstagramEventsJob, 'automations' do
  let(:channel) { Channel::Instagram.new(instagram_id: '1784', access_token: 'tok', expires_at: 1.day.from_now) }
  let(:inbox) { Inbox.new(name: 'Synthetic IG', channel: channel, enable_auto_assignment: false).tap { _1.save!(validate: false) } }
  let(:contact) { Contact.create!(name: 'Synthetic contact') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: 'ig-user-1') }
  let!(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:payload) { "aut-#{'a' * 24}-0" }

  before do
    allow_any_instance_of(Channel::Instagram).to receive(:subscribe)
    WebMock::API.stub_request(:post, %r{graph\.instagram\.com/.*/subscribed_apps}).to_return(status: 200, body: '{}')
    allow(Automations::Gatekeeper).to receive(:observe)
  end

  def entry(messaging) = [{ id: '1784', time: 1, messaging: [messaging] }]

  it 'an_aut_postback_reaches_the_gatekeeper_and_skips_the_standard_flow' do
    allow(Instagram::MessageText).to receive(:new)
    described_class.new.perform(entry(sender: { id: 'ig-user-1' }, recipient: { id: '1784' }, timestamp: 1,
                                      postback: { mid: 'mid-1', title: 'Sim', payload: payload }))
    expect(Instagram::MessageText).not_to have_received(:new)
    expect(Automations::Gatekeeper).to have_received(:observe).with(have_attributes(content: 'Sim'), selection: payload)
  end

  it 'a_postback_with_another_payload_is_still_skipped' do
    allow(Instagram::MessageText).to receive(:new)
    described_class.new.perform(entry(sender: { id: 'ig-user-1' }, recipient: { id: '1784' }, timestamp: 1,
                                      postback: { mid: 'mid-2', title: 'x', payload: 'amh-1' }))
    expect(Instagram::MessageText).not_to have_received(:new)
    expect(Automations::Gatekeeper).not_to have_received(:observe)
  end

  it 'a_stored_text_message_is_observed_by_the_gatekeeper' do
    allow_any_instance_of(Instagram::MessageText).to receive(:perform) do
      conversation.messages.create!(inbox: inbox, content: 'oi', message_type: :incoming, source_id: 'mid-3')
    end
    described_class.new.perform(entry(sender: { id: 'ig-user-1' }, recipient: { id: '1784' }, timestamp: 1,
                                      message: { mid: 'mid-3', text: 'oi' }))
    expect(Automations::Gatekeeper).to have_received(:observe).with(have_attributes(source_id: 'mid-3'), selection: nil)
  end
end
