# frozen_string_literal: true

module CraQualification
  module Interaction
    PROFILE = 'Qual opção melhor representa sua situação hoje?'
    DIAGNOSIS = 'Você tem um diagnóstico médico relacionado ao motivo do seu contato?'
    CLOSING = 'A equipe de atendimento do CR Advogados vai entrar em contato com você em breve.'
    PROFILES = {
      'militar' => 'Militar da reserva ou reformado',
      'pensionista' => 'Pensionista de militar',
      'aposentado' => 'Servidor público aposentado',
      'outra' => 'Outra situação'
    }.freeze
    DIAGNOSES = {
      'com' => 'Sim, com documento',
      'sem' => 'Sim, sem documento',
      'nenhum' => 'Sem diagnóstico'
    }.freeze

    module_function

    def selection(raw)
      message = raw[:message]
      return unless message.is_a?(Hash)

      native = message.dig(:interactiveResponseMessage, :nativeFlowResponseMessage, :paramsJson)
      native_id = JSON.parse(native, max_nesting: 4)['id'] if native.is_a?(String) && native.bytesize <= 2048 && native.start_with?('{')
      id = message.dig(:listResponseMessage, :singleSelectReply, :selectedRowId) ||
           message.dig(:buttonsResponseMessage, :selectedButtonId) ||
           message.dig(:templateButtonReplyMessage, :selectedId) || native_id
      id if id.is_a?(String) && id.match?(/\Acraq-[0-9a-f]{24}-[a-z]+\z/)
    rescue JSON::ParserError, TypeError
      nil
    end

    def request(step, token)
      case step
      when 'profile'
        rows = PROFILES.map do |id, title|
          # Legacy lists limit row titles to 24 characters.
          short, description = case id
                               when 'militar' then ['Militar', 'Da reserva ou reformado']
                               when 'aposentado' then ['Servidor público', 'Aposentado']
                               else [title, '']
                               end
          { title: short, rowId: "craq-#{token}-#{id}" }.merge(description.present? ? { description: description } : {})
        end
        ['sendList', { title: 'Sua situação', description: PROFILE, buttonText: 'Ver opções', footerText: 'CR Advogados', sections: [{ title: 'Opções', rows: rows }] }]
      when 'diagnosis'
        buttons = DIAGNOSES.map { |id, title| { type: 'reply', displayText: title, id: "craq-#{token}-#{id}" } }
        ['sendButtons', { title: DIAGNOSIS, buttons: buttons }]
      when 'closing'
        ['sendText', { text: CLOSING }]
      end
    end

    def label(selection)
      answer = selection.split('-').last
      PROFILES[answer] || DIAGNOSES[answer]
    end
  end
end
