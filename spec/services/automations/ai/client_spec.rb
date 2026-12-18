# frozen_string_literal: true

require 'rails_helper'
require 'webmock/rspec'

RSpec.describe Automations::Ai::Client do
  subject(:client) { described_class.new }

  let(:url) { 'https://api.openai.com/v1/chat/completions' }
  let(:history) { [{ 'role' => 'user', 'content' => 'texto-do-lead' }] }
  let(:content) { { 'situacao' => 'pensionista', 'doenca' => nil, 'intent' => 'answer', 'reply' => 'Certo.' } }

  before do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('AUTOMATIONS_OPENAI_API_KEY').and_return('test-key')
  end

  def completion(body) = { status: 200, body: { choices: [{ message: { content: body } }] }.to_json }

  def turn = client.turn(model: 'gpt-6-luna', system: 'sistema', history: history)

  it 'sends a strict schema and returns the parsed reply' do
    stub = stub_request(:post, url).with do |request|
      body = JSON.parse(request.body)
      request.headers['Authorization'] == 'Bearer test-key' && body['model'] == 'gpt-6-luna' &&
        body.dig('response_format', 'json_schema', 'strict') == true &&
        body['messages'].first == { 'role' => 'system', 'content' => 'sistema' } && body['messages'].last == history.first
    end.to_return(completion(content.to_json))

    expect(turn).to have_attributes(situacao: 'pensionista', doenca: nil, intent: 'answer', reply: 'Certo.')
    expect(stub).to have_been_requested.once
  end

  it 'tries once more and then gives up on timeout, server error or invalid JSON' do
    [-> { stub_request(:post, url).to_timeout },
     -> { stub_request(:post, url).to_return(status: 500, body: 'texto-do-lead') },
     -> { stub_request(:post, url).to_raise(Net::HTTPBadResponse) },
     -> { stub_request(:post, url).to_return(completion('nao e json')) },
     -> { stub_request(:post, url).to_return(completion(content.merge('intent' => 'outro').to_json)) }].each do |arrange|
      WebMock.reset!
      stub = arrange.call
      expect { turn }.to raise_error(Automations::Ai::Unavailable)
      expect(stub).to have_been_requested.twice
    end
  end

  it 'returns the person first name, or nil when the profile name is not one' do
    stub_request(:post, url).to_return(completion({ 'nome' => 'Maria' }.to_json), completion({ 'nome' => nil }.to_json))

    expect(client.first_name('Maria Souza')).to eq('Maria')
    expect(client.first_name('JCP')).to be_nil
  end

  it 'does not repeat a rejected request' do
    stub = stub_request(:post, url).to_return(status: 401)
    expect { turn }.to raise_error(Automations::Ai::Unavailable)
    expect(stub).to have_been_requested.once
  end

  it 'is unavailable without a key' do
    allow(ENV).to receive(:[]).with('AUTOMATIONS_OPENAI_API_KEY').and_return(nil)
    expect { turn }.to raise_error(Automations::Ai::Unavailable)
  end

  it 'never logs the conversation or the key' do
    logged = []
    %i[debug info warn error].each { |level| allow(Rails.logger).to receive(level) { |*args, &block| logged << [args, block&.call] } }
    stub_request(:post, url).to_return(status: 500, body: 'texto-do-lead')
    expect { turn }.to raise_error(Automations::Ai::Unavailable) do |error|
      expect(error.message).not_to include('texto-do-lead')
    end
    expect(logged.to_s).not_to include('texto-do-lead', 'test-key')
  end

  it 'transcribes a recorded answer' do
    stub_request(:post, 'https://api.openai.com/v1/audio/transcriptions').to_return(status: 200, body: { text: ' Sou pensionista ' }.to_json)
    file = double(attached?: true, download: 'abc', filename: 'a.ogg', content_type: 'audio/ogg')
    expect(client.transcribe(instance_double(Attachment, file: file))).to eq('Sou pensionista')
  end

  it 'returns nil when the transcription fails' do
    stub_request(:post, 'https://api.openai.com/v1/audio/transcriptions').to_return(status: 500)
    file = double(attached?: true, download: 'abc', filename: 'a.ogg', content_type: 'audio/ogg')
    expect(client.transcribe(instance_double(Attachment, file: file))).to be_nil
  end

  describe '#reminder' do
    def reminder = client.reminder(model: 'gpt-6-luna', system: 'sistema', history: history)

    it 'sends a strict schema and returns the draft' do
      stub = stub_request(:post, url).with do |request|
        body = JSON.parse(request.body)
        body.dig('response_format', 'json_schema', 'strict') == true && body.dig('response_format', 'json_schema', 'name') == 'retomada'
      end.to_return(completion({ 'send' => true, 'text' => 'Quer ver?' }.to_json))

      expect(reminder).to have_attributes(deliver: true, text: 'Quer ver?')
      expect(stub).to have_been_requested.once
    end

    it 'gives up on an invalid answer after a second try' do
      stub = stub_request(:post, url).to_return(completion({ 'send' => 'sim', 'text' => 1 }.to_json))
      expect { reminder }.to raise_error(Automations::Ai::Unavailable)
      expect(stub).to have_been_requested.twice
    end
  end
end

