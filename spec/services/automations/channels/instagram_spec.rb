# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Channels::Instagram do
  before { allow_any_instance_of(Channel::Instagram).to receive(:subscribe) }

  subject(:adapter) { described_class.new(conversation) }

  let(:channel) { Channel::Instagram.new(instagram_id: '1784', access_token: 'tok', expires_at: 1.day.from_now) }
  let(:inbox) { Inbox.new(name: 'Synthetic IG', channel: channel, enable_auto_assignment: false).tap { _1.save!(validate: false) } }
  let(:contact) { Contact.create!(name: 'Synthetic contact') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: 'ig-user-1') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }

  def options(count) = Array.new(count) { |i| { 'id' => "aut-#{'a' * 24}-#{i}", 'title' => "Opção #{i}" } }

  def captured_body
    body = nil
    allow(HTTParty).to receive(:post) do |url, **kwargs|
      expect(url).to eq('https://graph.instagram.com/v23.0/1784/messages')
      body = JSON.parse(kwargs[:body])
      instance_double(HTTParty::Response, success?: true, code: 200, parsed_response: { 'message_id' => 'mid-1' })
    end
    -> { body }
  end

  it 'two_options_build_a_button_template_with_postbacks' do
    body = captured_body
    expect(adapter.send_choice('Pergunta?', options(2), 't')).to eq('mid-1')
    payload = body.call.dig('message', 'attachment', 'payload')
    expect(payload['template_type']).to eq('button')
    expect(payload['buttons']).to eq([{ 'type' => 'postback', 'title' => 'Opção 0', 'payload' => "aut-#{'a' * 24}-0" },
                                      { 'type' => 'postback', 'title' => 'Opção 1', 'payload' => "aut-#{'a' * 24}-1" }])
    expect(body.call['recipient']).to eq('id' => 'ig-user-1')
  end

  it 'five_options_build_a_two_card_carousel_without_images' do
    body = captured_body
    adapter.send_choice('Pergunta?', options(5), 't')
    elements = body.call.dig('message', 'attachment', 'payload', 'elements')
    expect(elements.map { _1['title'] }).to eq(['Pergunta?', 'Mais opções'])
    expect(elements.map { _1['buttons'].size }).to eq([3, 2])
    expect(elements.flat_map(&:keys).uniq).to contain_exactly('title', 'buttons')
  end

  it 'thirty_options_make_ten_cards_and_thirty_one_are_refused' do
    body = captured_body
    adapter.send_choice('Pergunta?', options(30), 't')
    expect(body.call.dig('message', 'attachment', 'payload', 'elements').size).to eq(10)
    expect { adapter.send_choice('Pergunta?', options(31), 't') }.to raise_error(Automations::InvalidOptions)
  end

  it 'records the outgoing message as an imported automation message with the provider id' do
    captured_body
    adapter.send_choice('Pergunta?', options(2), 't')
    message = conversation.messages.find_by(source_id: 'mid-1')
    expect(message.content_attributes['automation']).to be(true)
    expect(message).to be_imported
  end

  it 'uncertain_response_is_not_resent' do
    allow(HTTParty).to receive(:post).and_raise(Net::ReadTimeout)
    expect(adapter.send_choice('Pergunta?', options(2), 't')).to be_nil
    expect(HTTParty).to have_received(:post).once
    expect(conversation.messages.last.source_id).to be_nil
  end

  it 'a_rejected_send_returns_nil' do
    allow(HTTParty).to receive(:post).and_return(instance_double(HTTParty::Response, success?: false, code: 400, parsed_response: { 'error' => {} }))
    expect(adapter.send_text('Oi')).to be_nil
  end

  it 'refuses_a_question_too_long_for_a_card_without_sending' do
    allow(HTTParty).to receive(:post)
    expect { adapter.send_choice('x' * 81, options(5), 't') }.to raise_error(Automations::InvalidOptions)
    expect(HTTParty).not_to have_received(:post)
  end

  it 'send_text_posts_a_plain_text_message' do
    body = captured_body
    expect(adapter.send_text('Olá')).to eq('mid-1')
    expect(body.call['message']).to eq('text' => 'Olá')
  end
end
