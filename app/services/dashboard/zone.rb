# frozen_string_literal: true

module Dashboard
  # O Rails do CRM roda em UTC, mas o dia de negócio da operação é o de São Paulo.
  # Todo o painel agrupa e delimita períodos nesse fuso (Dashboard::Zone.use envolve a requisição).
  module Zone
    NAME = 'America/Sao_Paulo'

    # Converte uma coluna `timestamp without time zone` (gravada em UTC) para o horário local.
    # (col AT TIME ZONE 'UTC') vira timestamptz; AT TIME ZONE NAME devolve o relógio de parede local.
    def self.local_sql(column)
      "((#{column} AT TIME ZONE 'UTC') AT TIME ZONE '#{NAME}')"
    end

    def self.use(&block)
      Time.use_zone(NAME, &block)
    end
  end
end
