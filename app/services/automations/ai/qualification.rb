# frozen_string_literal: true

module Automations
  module Ai
    # The MQL rule and the pre-qualification questions. The model only reads what the person said; whether
    # that qualifies is decided here.
    module Qualification
      SITUACOES = %w[militar_reforma militar_reserva militar_inativo pensionista servidor_aposentado na_ativa outra].freeze
      DOENCAS = %w[com_documento sem_documento sim sem_diagnostico].freeze
      ELIGIBLE = %w[militar_reforma pensionista servidor_aposentado].freeze

      SITUACAO_QUESTION = 'Hoje você é aposentado(a), pensionista de militar, militar ou ainda trabalha?'
      MILITAR_QUESTION = 'Você está na reserva ou na reforma?'
      DOENCA_QUESTION = 'Você tem alguma doença grave registrada em laudo ou relatório médico?'

      SITUACAO_LABELS = {
        'militar_reforma' => 'militar reformado', 'militar_reserva' => 'militar da reserva',
        'militar_inativo' => 'militar inativo', 'pensionista' => 'pensionista de militar',
        'servidor_aposentado' => 'servidor aposentado', 'na_ativa' => 'na ativa', 'outra' => 'outra situação'
      }.freeze
      DOENCA_LABELS = {
        'com_documento' => 'doença grave com documento', 'sem_documento' => 'doença grave sem documento',
        'sim' => 'doença grave (não informou se tem documento)', 'sem_diagnostico' => 'sem diagnóstico'
      }.freeze

      module_function

      # 'qualificado', 'nao_qualificado' or nil while an answer is still missing.
      def result(situacao, doenca)
        return unless situacao && doenca && situacao != 'militar_inativo'

        ELIGIBLE.include?(situacao) && doenca != 'sem_diagnostico' ? 'qualificado' : 'nao_qualificado'
      end

      # The next question still to be answered.
      def question(situacao, _doenca)
        case situacao
        when nil then SITUACAO_QUESTION
        when 'militar_inativo' then MILITAR_QUESTION
        else DOENCA_QUESTION
        end
      end
    end
  end
end
