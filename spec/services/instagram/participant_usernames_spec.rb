# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Instagram::ParticipantUsernames do
  let(:channel) { instance_double(Channel::Instagram, access_token: 'tok') }
  let(:inbox) { instance_double(Inbox, id: 'inbox-1', channel: channel) }

  before do
    allow(MetaBaseUrl).to receive(:enabled?).and_return(false)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
  end

  it 'maps participant ids to usernames across pages' do
    page1 = instance_double(HTTParty::Response, success?: true, body: {
      data: [{ participants: { data: [{ id: 'a', username: 'ana' }] } }],
      paging: { next: 'https://graph.instagram.com/next' }
    }.to_json)
    page2 = instance_double(HTTParty::Response, success?: true, body: {
      data: [{ participants: { data: [{ id: 'b', username: 'bia' }] } }]
    }.to_json)
    allow(HTTParty).to receive(:get).and_return(page1, page2)

    expect(described_class.new(inbox: inbox).call).to eq('a' => 'ana', 'b' => 'bia')
  end

  it 'returns an empty map when Meta refuses the request' do
    allow(HTTParty).to receive(:get).and_return(instance_double(HTTParty::Response, success?: false))

    expect(described_class.new(inbox: inbox).call).to eq({})
  end
end
