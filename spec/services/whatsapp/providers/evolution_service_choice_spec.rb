# frozen_string_literal: true

require 'rails_helper'
require 'webmock'

RSpec.describe Whatsapp::Providers::EvolutionService, '#send_choice' do
  # Scoped on purpose (see spec/services/automations/typebot/client_spec.rb): restore the WebMock state we found.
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

  let(:provider_config) { { 'api_url' => 'https://evo.example.com', 'admin_token' => 'tok', 'instance_name' => 'inst' } }
  let(:channel) { instance_double(Channel::Whatsapp, provider_config: provider_config) }
  let(:service) { described_class.new(whatsapp_channel: channel) }
  let(:token) { '0123456789abcdef01234567' }

  # Matchers from webmock/rspec are intentionally not loaded; count through the registry.
  def times_requested(stub)
    WebMock::RequestRegistry.instance.times_executed(stub.request_pattern)
  end

  def stub_evolution(endpoint, expected_body, response_body: { key: { id: 'WAMID1' } }, status: 201)
    stub_request(:post, "https://evo.example.com/message/#{endpoint}/inst")
      .with(headers: { 'apikey' => 'tok' }, body: expected_body.to_json)
      .to_return(status: status, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  it 'sends up to 3 options as sendButtons, same body as the CRA triage' do
    options = [{ 'id' => "aut-#{token}-a1", 'title' => 'Sim' }, { id: "aut-#{token}-a2", title: 'Não' }]
    stub = stub_evolution('sendButtons', {
                            title: 'Posso continuar?',
                            buttons: [{ type: 'reply', displayText: 'Sim', id: "aut-#{token}-a1" },
                                      { type: 'reply', displayText: 'Não', id: "aut-#{token}-a2" }],
                            number: '5511999999999'
                          })

    expect(service.send_choice('5511999999999', 'Posso continuar?', options)).to eq('WAMID1')
    expect(times_requested(stub)).to eq(1)

    endpoint, triage = CraQualification::Interaction.button_request('Posso continuar?', { 'a1' => 'Sim', 'a2' => 'Não' }, token)
    expect(endpoint).to eq('sendButtons')
    expect(triage[:buttons].map { |b| b.except(:id) }).to eq([{ type: 'reply', displayText: 'Sim' }, { type: 'reply', displayText: 'Não' }])
  end

  it 'sends 4..10 options as sendList with 24-char row titles and empty header/footer, same body as the CRA triage' do
    long = 'Um título muito mais longo que vinte e quatro'
    options = %w[a b c d e].map { |k| { 'id' => "aut-#{token}-#{k}", 'title' => k == 'e' ? long : "Opção #{k}" } }
    rows = options.map { |o| { title: o['title'].truncate(24), rowId: o['id'] } }
    stub = stub_evolution('sendList', {
                            title: '', description: 'Escolha', buttonText: 'Ver opções', footerText: '',
                            sections: [{ title: 'Opções', rows: rows }], number: '5511999999999'
                          })

    expect(service.send_choice('5511999999999', 'Escolha', options)).to eq('WAMID1')
    expect(times_requested(stub)).to eq(1)

    endpoint, triage = CraQualification::Interaction.list_request('Escolha', rows)
    expect(endpoint).to eq('sendList')
    expect(triage.except(:description)).to include(title: '', buttonText: 'Ver opções', footerText: '')
  end

  it 'returns nil when the provider does not acknowledge with a message id' do
    stub_evolution('sendButtons', { title: 'q', buttons: [{ type: 'reply', displayText: 'x', id: 'aut-1' }], number: '55' }, response_body: {})
    expect(service.send_choice('55', 'q', [{ 'id' => 'aut-1', 'title' => 'x' }])).to be_nil
  end

  it 'returns nil on HTTP failure' do
    stub_request(:post, 'https://evo.example.com/message/sendButtons/inst').to_return(status: 500, body: 'boom')
    expect(service.send_choice('55', 'q', [{ 'id' => 'aut-1', 'title' => 'x' }])).to be_nil
  end

  it 'raises on 0 or more than 10 options without calling the provider' do
    any_post = stub_request(:post, /evo\.example\.com/)
    expect { service.send_choice('55', 'q', []) }.to raise_error(ArgumentError)
    expect { service.send_choice('55', 'q', Array.new(11) { |i| { 'id' => "aut-#{i}", 'title' => 't' } }) }.to raise_error(ArgumentError)
    expect(times_requested(any_post)).to eq(0)
  end
end
