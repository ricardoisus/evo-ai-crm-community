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

    it 'reads a free-text question, image balloons and #crm dado lines' do
      body[:messages] = [rich([{ text: 'Oi!' }]), { type: 'image', content: { url: 'https://cdn.example.com/a.jpg' } },
                         rich([{ text: '#crm dado nome=Maria Souza' }], [{ text: '#crm dado Qual a cidade?=Joinville' }]),
                         rich([{ text: 'Seu e-mail?' }])]
      body[:input] = { type: 'email input', options: {} }
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_return(status: 200, body: body.to_json, headers: headers)
      step = client.start('pub1')
      expect(step.input_kind).to eq('text')
      expect(step.options).to eq([])
      expect(step.items).to eq([{ 'kind' => 'text', 'text' => 'Oi!' }, { 'kind' => 'image', 'url' => 'https://cdn.example.com/a.jpg' },
                                { 'kind' => 'text', 'text' => 'Seu e-mail?' }])
      expect(step.data).to eq('nome' => 'Maria Souza', 'Qual a cidade?' => 'Joinville')
    end

    it 'reads the conversational form of the question from #crm lembrete' do
      body[:messages] = [rich([{ text: 'O seu melhor e-mail?' }], [{ text: '#crm lembrete=qual é o seu melhor e-mail?' }])]
      body[:input] = { id: 'in-email', type: 'email input', options: {} }
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_return(status: 200, body: body.to_json, headers: headers)
      step = client.start('pub1')
      expect(step.reminder_question).to eq('qual é o seu melhor e-mail?')
      expect(step.input_id).to eq('in-email')
      expect(step.texts).to eq(['O seu melhor e-mail?'])
    end

    it 'sends prefilled variables to startChat' do
      stub = stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat")
             .with(body: { prefilledVariables: { nome: 'Maria' } }.to_json)
             .to_return(status: 200, body: body.to_json, headers: headers)
      client.start('pub1', { 'nome' => 'Maria' })
      assert_requested(stub)
    end

    it 'reads any result name from #crm resultado' do
      body[:messages] = [rich([{ text: '#crm resultado=cadastro' }])]
      body.delete(:input)
      stub_request(:post, "#{base}/api/v1/typebots/pub1/startChat").to_return(status: 200, body: body.to_json, headers: headers)
      step = client.start('pub1')
      expect(step.commands).to eq([[:result, 'cadastro']])
      expect(step.input_kind).to be_nil
    end

    it 'raises Unavailable for an input it cannot relay (file upload)' do
      body[:input] = { type: 'file input' }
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
