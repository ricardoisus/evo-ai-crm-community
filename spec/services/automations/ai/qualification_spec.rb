# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Ai::Qualification do
  def result(situacao, doenca) = described_class.result(situacao, doenca)

  it 'qualifies the three profiles with a serious illness, with or without the document' do
    %w[militar_reforma pensionista servidor_aposentado].each do |situacao|
      %w[com_documento sem_documento sim].each { |doenca| expect(result(situacao, doenca)).to eq('qualificado') }
      expect(result(situacao, 'sem_diagnostico')).to eq('nao_qualificado')
    end
  end

  it 'never qualifies reserve, active duty or other situations' do
    %w[militar_reserva na_ativa outra].each do |situacao|
      %w[com_documento sem_documento sim sem_diagnostico].each { |doenca| expect(result(situacao, doenca)).to eq('nao_qualificado') }
    end
  end

  it 'has no result while something is missing' do
    expect(result(nil, 'com_documento')).to be_nil
    expect(result('militar_inativo', 'com_documento')).to be_nil
    expect(result('pensionista', nil)).to be_nil
  end

  it 'asks the next missing question' do
    expect(described_class.question(nil, nil)).to eq(
      'Hoje você é aposentado(a), pensionista de militar, militar ou ainda trabalha?'
    )
    expect(described_class.question('militar_inativo', nil)).to eq('Você está na reserva ou na reforma?')
    expect(described_class.question('pensionista', nil)).to eq(
      'Você tem alguma doença grave registrada em laudo ou relatório médico?'
    )
  end
end
