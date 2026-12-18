# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Ai::Prompt do
  let(:automation) { Automation.new(settings: { 'ai_takeover' => { 'closing_text' => 'x', 'instructions' => 'Atendemos todo o Brasil.' } }) }
  let(:system) { described_class.system(automation, 'Você está na reserva ou na reforma?') }

  it 'carries the script, the limits, the pending question and the instructions of the screen' do
    expect(system).to include('atendimento do CR Advogados', 'honorários', 'Você está na reserva ou na reforma?',
                              'Atendemos todo o Brasil.', Automations::Ai::Qualification::SITUACAO_QUESTION)
  end

  it 'never lets the agent talk about its own backend or call itself automatic' do
    expect(system).to include('NUNCA FALE DOS BASTIDORES', 'Nunca escreva "assistente automático"')
    expect(system).not_to include('diga que é o assistente automático')
  end

  it 'explains who is talking to a person who does not know why they are here' do
    expect(system).to include('QUANDO A PESSOA NÃO SABE POR QUE ESTÁ AQUI', 'Aqui é o CR Advogados', 'Quem analisa cada caso')
  end

  it 'hands a person who insists on audio or cannot read to the team' do
    expect(system).to include('ÁUDIO E DIFICULDADE PARA LER', 'wants_human')
  end

  it 'uses the facts configured on the automation instead of the default ones' do
    automation.settings['ai_takeover']['reminder_facts'] = '- Fato do escritório.'
    expect(system).to include('- Fato do escritório.')
    expect(system).not_to include('últimos 5 anos')
  end
end
