# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Ai::ReminderPrompt do
  let(:automation) { Automation.new(settings: { 'ai_takeover' => { 'closing_text' => 'x' } }) }

  def prompt(facts = {}, **opts) = described_class.system(automation, index: 2, size: 5, facts: facts, **opts)

  it 'states the step, what is known, what is missing and the name' do
    text = prompt({ 'situacao' => 'militar_reforma' }, name: 'Maria')
    expect(text).to include('ETAPA: 3 de 5', 'situação: militar reformado', 'Você tem alguma doença grave', 'NOME: Maria')
  end

  it 'says nothing is known yet and that there is no name' do
    expect(prompt).to include('nada ainda', 'NOME: nenhum')
  end

  it 'uses the facts of the automation when configured, and the default ones otherwise' do
    expect(prompt).to include('últimos 5 anos')
    automation.settings['ai_takeover']['reminder_facts'] = '- Fato do escritório.'
    expect(prompt).to include('- Fato do escritório.')
    expect(prompt).not_to include('últimos 5 anos')
  end

  it 'never talks about the backend' do
    expect(prompt).to include('Nunca fale dos bastidores', 'Aqui é o CR Advogados')
  end

  it 'keeps the limits and the rule for who the benefit does not reach' do
    expect(prompt).to include('Não opine sobre o caso', 'Militar na reserva, na ativa ou outra situação', 'send false')
  end
end
