# frozen_string_literal: true

module WhatsappTracking
  # Which combinations of origin, event and destination can actually produce a
  # conversion, so a rule that would never fire is refused instead of published.
  module CraRouting
    ORIGINS = %w[website chat ctwa].freeze

    module_function

    def channel(dataset_id)
      case dataset_id
      when CraConversion::WEBSITE_DATASET then 'website'
      when CraConversion::MESSAGING_DATASET then 'messaging'
      end
    end

    def problems(setup, dataset_id)
      channel = channel(dataset_id)
      return ['O dataset deste destino não é um dos datasets da CRA, nada seria enviado.'] unless channel

      [origin_problem(setup.dig('filters', 'origin'), channel), event_problem(setup, channel)].compact
    end

    def origin_problem(origin, channel)
      return if origin.nil?
      return 'Escolha uma origem disponível: Site, Click to WhatsApp ou Chat.' unless ORIGINS.include?(origin)
      return 'A origem Click to WhatsApp só envia para o dataset de mensagens.' if origin == 'ctwa' && channel != 'messaging'

      'As origens Site e Chat só enviam para o dataset do site.' if origin != 'ctwa' && channel != 'website'
    end

    def event_problem(setup, channel)
      case setup['event_name']
      when 'Lead'
        'No dataset de mensagens o evento é LeadSubmitted, não Lead.' if channel == 'messaging'
      when 'LeadSubmitted'
        'No dataset do site o evento é Lead, não LeadSubmitted.' if channel == 'website'
      when 'MQL'
        'Para medir MQL no WhatsApp, use o evento QualifiedLead.' if channel == 'messaging'
      when 'QualifiedLead'
        'QualifiedLead só é registrado com o gatilho Entrada em etapa.' unless setup['trigger'] == 'stage_entered'
      end
    end
  end
end
