# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Ai::Prompt do
  let(:automation) { Automation.new(settings: { 'ai_takeover' => { 'closing_text' => 'x', 'instructions' => 'Atendemos todo o Brasil.' } }) }
  let(:system) { described_class.system(automation, 'Você está na reserva ou na reforma?') }

  it 'carries the script, the limits, the pending question and the instructions of the screen' do
    expect(system).to include('atendimento do CR Advogados', 'assistente automático', 'honorários', 'Você está na reserva ou na reforma?',
                              'Atendemos todo o Brasil.', Automations::Ai::Qualification::SITUACAO_QUESTION)
  end
end
