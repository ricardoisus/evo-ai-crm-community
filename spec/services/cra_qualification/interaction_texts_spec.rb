# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CraQualification::Interaction do
  let(:channel) { Struct.new(:provider_config).new(provider_config) }
  let(:provider_config) { {} }

  it 'uses the defaults without custom texts' do
    expect(described_class.request('welcome', 'tok', channel)).to eq(['sendText', { text: described_class::WELCOME }])
  end

  context 'with edited texts' do
    let(:provider_config) { { 'cra_qualification_texts' => { 'welcome' => 'Oi!', 'closing' => ' ', 'diagnosis' => 'Laudo?' } } }

    it 'applies the welcome text and keeps the default for blanks' do
      expect(described_class.request('welcome', 'tok', channel).last).to eq(text: 'Oi!')
      expect(described_class.request('closing', 'tok', channel).last).to eq(text: described_class::CLOSING)
      expect(described_class.request('diagnosis', 'tok', channel).last[:title]).to eq('Laudo?')
    end
  end
end
