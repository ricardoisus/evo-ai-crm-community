# frozen_string_literal: true

require 'rails_helper'
require 'webmock'

RSpec.describe Automations::Typebot::Client do
  # Scoped on purpose: webmock/rspec would enable WebMock globally and break specs that rely on real callbacks.
  # Other spec files may already have enabled it, so restore whatever state we found.
  include WebMock::API

  around do |example|
    was_enabled = !Net::HTTP.equal?(WebMock::HttpLibAdapters::NetHttpAdapter::OriginalNetHTTP)
    WebMock.enable!
    begin
      example.run
    ensure
      WebMock.reset!
      WebMock.disable! unless was_enabled
    end
  end

  let(:base) { 'https://typebot.example.com' }
  let(:client) { described_class.new(base_url: base) }
  let(:headers) { { 'Content-Type' => 'application/json' } }

  def rich(*paragraphs)
    { type: 'text', content: { richText: paragraphs.map { |p| { type: 'p', children: p } } } }
  end

  describe '#start' do
    let(:body) do
      {
        sessionId: 'sess-1',
        messages: [rich([{ text: 'Olá, ' }, { bold: true, text: 'tudo bem?' }], [{ type: 'inline-var', children: [{ text: 'Ricardo' }] }])],
        input: { type: 'choice input', items: [{ id: 'a', content: 'Sim' }, { id: 'b', content: 'Não' }] }
      }
    end

    it 'posts to startChat and parses the step' do
      stub = stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat")
             .with(headers: { 'User-Agent' => 'EvoCRM-Automations' })
             .to_return(status: 200, body: body.to_json, headers: headers)
      step = client.start('pub1')
      assert_requested(stub)
      expect(step.session_id).to eq('sess-1')
      expect(step.texts).to eq(["Olá, tudo bem?\nRicardo"])
      expect(step.commands).to eq([])
      expect(step.options).to eq([{ 'typebot_id' => 'a', 'title' => 'Sim', 'description' => '', 'content' => 'Sim' },
                                  { 'typebot_id' => 'b', 'title' => 'Não', 'description' => '', 'content' => 'Não' }])
      expect(step.raw_input_type).to eq('choice input')
    end

    it 'keeps one blank line between paragraphs and drops empty edges' do
      body[:messages] = [rich([{ text: '' }], [{ text: 'Um' }], [{ text: '' }], [{ text: '' }], [{ text: 'Dois' }], [{ text: '' }])]
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_return(status: 200, body: body.to_json, headers: headers)
      expect(client.start('pub1').texts).to eq(["Um\n\nDois"])
    end

    it 'splits "Title | description" into a row title, a description and the original content' do
      body[:input] = { type: 'choice input', items: [{ id: 'a', content: 'Militar inativo | Da reserva ou reformado' },
                                                      { id: 'b', content: ' Na ativa |Servidor público | ou militar ' },
                                                      { id: 'c', content: 'Outra situação' }] }
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_return(status: 200, body: body.to_json, headers: headers)

      options = client.start('pub1').options

      expect(options[0]).to eq('typebot_id' => 'a', 'title' => 'Militar inativo', 'description' => 'Da reserva ou reformado',
                               'content' => 'Militar inativo | Da reserva ou reformado')
      expect(options[1]).to include('title' => 'Na ativa', 'description' => 'Servidor público | ou militar')
      expect(options[2]).to include('title' => 'Outra situação', 'description' => '')
    end

    it 'raises Unavailable for a non-choice input' do
      body[:input] = { type: 'text input' }
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_return(status: 200, body: body.to_json, headers: headers)
      expect { client.start('pub1') }.to raise_error(Automations::Typebot::Unavailable)
    end

    it 'raises Unavailable on 5xx' do
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_return(status: 502, body: 'x')
      expect { client.start('pub1') }.to raise_error(Automations::Typebot::Unavailable)
    end

    it 'raises Unavailable on timeout' do
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_timeout
      expect { client.start('pub1') }.to raise_error(Automations::Typebot::Unavailable)
    end

    it 'raises Unavailable on connection failure' do
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_raise(SocketError)
      expect { client.start('pub1') }.to raise_error(Automations::Typebot::Unavailable)
    end
  end

  describe '#continue' do
    let(:url) { "#{base}/api/v1/sessions/sess-1/continueChat" }

    it 'sends the text message and parses commands, hiding #crm lines' do
      msgs = { messages: [rich([{ text: 'Obrigado!' }], [{ text: '#crm resultado=qualificado' }])] }
      stub = stub_request(:post, url)
             .with(body: { 'message' => { 'type' => 'text', 'text' => 'Sim' } })
             .to_return(status: 200, body: msgs.to_json, headers: headers)
      step = client.continue('sess-1', 'Sim')
      assert_requested(stub)
      expect(step.session_id).to eq('sess-1')
      expect(step.texts).to eq(['Obrigado!'])
      expect(step.commands).to eq([[:result, 'qualificado']])
      expect(step.options).to be_nil
    end

    it 'parses all command kinds' do
      msgs = { messages: [rich([{ text: '#crm resultado=nao_qualificado' }], [{ text: '#crm humano' }], [{ text: '#crm foo' }])] }
      stub_request(:post, url).to_return(status: 200, body: msgs.to_json, headers: headers)
      step = client.continue('sess-1', 'x')
      expect(step.texts).to eq([])
      expect(step.commands).to eq([[:result, 'nao_qualificado'], [:human], [:unknown]])
    end

    it 'raises Unavailable on 404' do
      stub_request(:post, url).to_return(status: 404, body: '{}')
      expect { client.continue('sess-1', 'Sim') }.to raise_error(Automations::Typebot::Unavailable)
    end
  end
end
