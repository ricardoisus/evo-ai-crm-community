# frozen_string_literal: true

class WhatsappTrackingRule < ApplicationRecord
  TRIGGERS = %w[message_received message_sent stage_entered].freeze
  FREQUENCIES = %w[occurrence contact acquisition].freeze
  OPERATORS = %w[exact contains starts_with].freeze
  MODES = %w[test production].freeze
  FIELDS = %w[trigger frequency filters text event_name destination_id mode].freeze
  STANDARD_EVENTS = %w[Lead LeadSubmitted QualifiedLead].freeze
  # Messages reach the operator as written: no attribute names or internal keys.
  LABELS = { 'trigger' => 'Gatilho', 'frequency' => 'Frequência', 'event_name' => 'Evento Meta',
             'destination_id' => 'Destino Meta', 'mode' => 'Modo', 'stage_id' => 'Etapa de destino' }.freeze

  belongs_to :inbox
  validate :valid_name
  validate :valid_draft

  # Why the saved draft cannot be published yet; empty when it can.
  def publish_problems
    missing = %w[trigger frequency event_name destination_id mode].reject { |field| draft[field].present? }
    missing << 'stage_id' if draft['trigger'] == 'stage_entered' && draft.dig('filters', 'stage_id').blank?
    missing.any? ? ["Preencha: #{missing.map { |field| LABELS.fetch(field) }.join(', ')}"] : routing_problems
  end

  def publish!
    problems = publish_problems
    if problems.any?
      problems.each { |problem| errors.add(:base, problem) }
      raise ActiveRecord::RecordInvalid, self
    end

    update!(published: draft.deep_dup, active: true)
  end

  def simulate(event)
    return :missing_trigger unless draft['trigger']

    result = matcher(event).result
    return result unless result == :matched
    return :incomplete_draft unless destination

    reachable?(event['origin']) ? result : :destination_mismatch
  end

  # Which of the saved filters the example event does not satisfy.
  def failed_filters(event)
    matcher(event).failed_filters
  end

  private

  def matcher(event)
    input = event.merge('account_id' => inbox_id, 'inbox_id' => inbox_id)
    WhatsappTracking::RuleMatcher.new(draft.merge('account_id' => inbox_id), input)
  end

  def destination
    WhatsappTrackingDestination.find_by(id: draft['destination_id'], inbox_id: inbox_id)
  end

  def routing_problems
    WhatsappTracking::CraRouting.problems(draft, destination&.dataset_id)
  end

  # Would the example event reach the chosen destination at all?
  def reachable?(origin)
    setup = draft.merge('filters' => draft.fetch('filters', {}).merge({ 'origin' => origin }.compact))
    WhatsappTracking::CraRouting.problems(setup, destination.dataset_id).empty?
  end

  def valid_name
    errors.add(:base, 'Informe o nome da regra.') if name.blank?
    errors.add(:base, 'O nome da regra passa de 120 caracteres.') if name.to_s.length > 120
  end

  def valid_draft
    errors.add(:base, 'A caixa precisa ser de WhatsApp.') unless inbox&.whatsapp?
    unless draft.is_a?(Hash) && (draft.keys - FIELDS).empty?
      errors.add(:base, 'Configuração com campos desconhecidos.')
      return
    end

    validate_choice('trigger', TRIGGERS)
    validate_choice('frequency', FREQUENCIES)
    validate_choice('mode', MODES)
    if draft.key?('event_name') && (!draft['event_name'].is_a?(String) || !WhatsappTracking::MetaEvent::EVENT_NAME.match?(draft['event_name']))
      errors.add(:base, 'Evento Meta inválido: comece com letra e use apenas letras, números e _.')
    end
    validate_event_spelling
    validate_filters if draft.key?('filters')
    validate_text if draft.key?('text')
    validate_destination if draft.key?('destination_id')
  end

  # Meta matches names exactly, so a miscapitalised standard event would be
  # sent as an unrelated custom one.
  def validate_event_spelling
    name = draft['event_name'].to_s
    standard = STANDARD_EVENTS.find { |event| event.casecmp?(name) }
    errors.add(:base, "Escreva o Evento Meta exatamente assim: #{standard}.") if standard && standard != name
  end

  def validate_choice(key, choices)
    errors.add(:base, "#{LABELS.fetch(key)} inválido.") if draft.key?(key) && !choices.include?(draft[key])
  end

  def validate_destination
    return if WhatsappTrackingDestination.exists?(id: draft['destination_id'], inbox_id: inbox_id)

    errors.add(:base, 'Escolha um destino Meta desta caixa.')
  end

  def validate_filters
    filters = draft['filters']
    return if filters.is_a?(Hash) && (filters.keys - WhatsappTracking::RuleMatcher::FILTERS.keys).empty? &&
              filters.values.all? { |value| value.is_a?(String) && value.length.between?(1, 120) } &&
              (!filters.key?('inbox_id') || filters['inbox_id'] == inbox_id)

    errors.add(:base, 'Filtros inválidos.')
  end

  def validate_text
    text = draft['text']
    return if draft['trigger'] != 'stage_entered' && text.is_a?(Hash) && text.keys.sort == %w[operator value] &&
              OPERATORS.include?(text['operator']) && text['value'].is_a?(String) && text['value'].strip.length.between?(1, 500)

    errors.add(:base, 'Preencha o texto da condição.')
  end
end
