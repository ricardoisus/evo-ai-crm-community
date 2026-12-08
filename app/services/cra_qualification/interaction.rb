# frozen_string_literal: true

module CraQualification
  module Interaction
    WELCOME = "Olá! Seja bem-vindo(a) ao CR Advogados! ⚖️\n\n" \
              "Para que possamos entender melhor o seu caso e orientá-lo, vamos fazer algumas perguntas iniciais.\n\n" \
              '*Basta selecionar as opções que correspondem à sua situação.*'
    PROFILE = 'Qual opção melhor representa sua situação hoje?'
    MILITARY_STATUS = 'Você está na reserva ou na reforma?'
    DIAGNOSIS = 'Você possui alguma doença grave registrada em laudo ou relatório médico?'
    CLOSING = "A equipe de atendimento do CR Advogados vai entrar em contato com você em breve.\n\n" \
              'Enquanto isso, salve nosso contato para não perder nenhuma atualização importante sobre o seu atendimento.'
    PROFILES = {
      'militar' => 'Militar inativo',
      'pensionista' => 'Pensionista de militar',
      'aposentado' => 'Servidor público aposentado',
      'ativa' => 'Servidor público ou militar na ativa',
      'outra' => 'Outra situação'
    }.freeze
    DIRECT_DIAGNOSIS_PROFILES = %w[pensionista aposentado].freeze
    MILITARY_STATUSES = {
      'reserva' => 'Na reserva',
      'reforma' => 'Na reforma'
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

    TEXT_KEYS = { 'welcome' => WELCOME, 'profile' => PROFILE, 'military_status' => MILITARY_STATUS,
                  'diagnosis' => DIAGNOSIS, 'closing' => CLOSING }.freeze
    MAX_TEXT_LENGTH = 1000

    # Texts the team edited on the settings screen (inbox provider_config), falling back to the defaults.
    def texts(channel = nil)
      custom = channel&.provider_config.to_h['cra_qualification_texts']
      custom = {} unless custom.is_a?(Hash)
      TEXT_KEYS.to_h { |key, default| [key, custom[key].is_a?(String) && custom[key].strip.present? ? custom[key] : default] }
    end

    def request(step, token, channel = nil)
      t = texts(channel)
      case step
      when 'welcome'
        ['sendText', { text: t['welcome'] }]
      when 'profile'
        rows = PROFILES.map do |id, title|
          # Legacy lists limit row titles to 24 characters.
          short, description = case id
                               when 'militar' then [title, 'Da reserva ou reformado']
                               when 'aposentado' then ['Servidor público', 'Aposentado']
                               when 'ativa' then ['Na ativa', 'Servidor público ou militar']
                               else [title, '']
                               end
          { title: short, rowId: "craq-#{token}-#{id}" }.merge(description.present? ? { description: description } : {})
        end
        list_request(t['profile'], rows)
      when 'military_status'
        button_request(t['military_status'], MILITARY_STATUSES, token)
      when 'diagnosis', 'reform_diagnosis', 'info_diagnosis'
        button_request(t['diagnosis'], DIAGNOSES, token)
      when 'closing'
        ['sendText', { text: t['closing'] }]
      end
    end

    def button_request(question, options, token)
      buttons = options.map { |id, title| { type: 'reply', displayText: title, id: "craq-#{token}-#{id}" } }
      buttons_request(question, buttons)
    end

    # Request bodies shared with the generic interactive send (Whatsapp::Providers::EvolutionService#send_choice).
    def buttons_request(question, buttons)
      ['sendButtons', { title: question, buttons: buttons }]
    end

    def list_request(question, rows)
      ['sendList', { title: '', description: question, buttonText: 'Ver opções', footerText: '', sections: [{ title: 'Opções', rows: rows }] }]
    end

    # options: [{ 'id' => 'aut-...', 'title' => '...' }] (string or symbol keys); 1..3 buttons, 4..10 list rows.
    def choice_request(question, options)
      choices = Array(options).map { |o| o.to_h.with_indifferent_access }
      raise ArgumentError, "interactive choice needs 1..10 options, got #{choices.size}" unless (1..10).cover?(choices.size)

      if choices.size <= 3
        buttons_request(question, choices.map { |o| { type: 'reply', displayText: o[:title], id: o[:id] } })
      else
        list_request(question, choices.map { |o| choice_row(o) })
      end
    end

    # Lists show a short description under the title. Buttons have no room for it.
    def choice_row(option)
      row = { title: option[:title].to_s.truncate(24), rowId: option[:id] }
      description = option[:description].to_s.strip
      description.present? ? row.merge(description: description.truncate(72)) : row
    end

    def label(selection)
      answer = selection.split('-').last
      PROFILES[answer] || MILITARY_STATUSES[answer] || DIAGNOSES[answer]
    end
  end
end
