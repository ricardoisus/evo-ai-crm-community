require 'rails_helper'
require Rails.root.join('spec/support/vetorial_agent_rig')

# Message has default_scope ascending: appending .order(desc) silently does nothing.
RSpec.describe 'Vetorial agent history order', type: :request do
  include VetorialAgentRig

  let(:secret) { 's' * 40 }

  before do
    allow(ENV).to receive(:fetch).with('VETORIAL_AGENT_SECRET_FILE', nil).and_return(nil)
    allow(ENV).to receive(:fetch).with('VETORIAL_AGENT_SECRET', '').and_return(secret)
  end

  def add(index, type, at)
    attributes = { inbox: box, source: :imported, message_type: type, content: "m#{index}", created_at: at }
    attributes[:sender] = contact if type == :incoming
    conversation.messages.create!(attributes)
  end

  def history(before = nil)
    path = "/internal/vetorial_agent/#{conversation.id}"
    get path, params: before ? { before: before } : nil,
              headers: VetorialAgent::Signature.headers('', method: 'GET', path: path)
    expect(response.status).to eq(200)
    response.parsed_body
  end

  it 'delivers oldest to newest, so the last message is the latest one' do
    Message.where(conversation_id: conversation.id).delete_all
    add(1, :incoming, 3.days.ago)
    add(2, :outgoing, 2.days.ago)
    add(3, :outgoing, 1.day.ago)
    messages = history['messages']
    expect(messages.pluck('content')).to eq(%w[m1 m2 m3])
    expect(messages.last['role']).to eq('assistant')
  end

  it 'pages from the newest block backwards without gaps' do
    Message.where(conversation_id: conversation.id).delete_all
    60.times { |i| add(i, :incoming, (600 - i).minutes.ago) }
    first = history
    expect(first['messages'].pluck('content')).to eq((10..59).map { |i| "m#{i}" })
    older = history(first['next_before'])
    expect(older['messages'].pluck('content')).to eq((0..9).map { |i| "m#{i}" })
  end
end
