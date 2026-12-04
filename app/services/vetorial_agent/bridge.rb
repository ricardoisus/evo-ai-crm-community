class VetorialAgent::Bridge
  class Rejected < StandardError; end
  FIELDS = %w[especialidade cidade atendimento_particular anos_particular contexto_clinico objecoes interesse_nivel origem proxima_acao
              tipo_contato segmento necessidade].freeze
  CONTACT_TYPES = %w[possivel_cliente fornecedor candidato cliente_atual outro].freeze
  TYPE_LABELS = { 'fornecedor' => 'fornecedor', 'candidato' => 'candidato', 'cliente_atual' => 'cliente-atual' }.freeze
  MEETING_STATUSES = %w[booked rescheduled cancelled].freeze
  MEETING_LABEL = 'reuniao-agendada'.freeze
  LABELS = %w[mql-declarado reuniao-agendada sem-aderencia objecao-preco objecao-tempo objecao-ja-tentei pediu-humano fora-de-escopo
              aguardando-lead retomada spam fornecedor candidato cliente-atual].freeze

  def initialize(conversation)
    @conversation = conversation
  end

  def call(data)
    @conversation.with_lock do
      existing = VetorialAgent::Command.find_by(key: data['key'])
      if existing
        raise Rejected unless existing.conversation_id == @conversation.id && receipt_replay?(existing, data)

        next existing.result.merge('status' => existing.status)
      end
      state = authorized_state(data)
      next media(data) if %w[media analysis_media].include?(data['kind'])

      command = VetorialAgent::Command.create!(conversation: @conversation, key: data['key'], kind: data.fetch('kind'), payload: data)
      result = execute(command, state, data)
      command.update!(result: result, status: command.kind == 'send' ? 'pending' : 'done')
      result.merge('status' => command.status)
    end
  end

  private

  # A completed A14 effect retains its original payload. Promotion may add a
  # fence to a receipt lookup, but must never recreate or alter that effect.
  def receipt_replay?(command, data)
    return true if command.payload == data
    return false unless %w[sent done].include?(command.status)

    fence_keys = %w[revision policy_epoch sha256]
    deployment = VetorialAgent::Deployment.for_conversation(@conversation)
    deployment && deployment.command_current?(data) &&
      command.payload.except(*fence_keys) == data.except(*fence_keys)
  end

  def authorized_state(data)
    deployment = VetorialAgent::Deployment.for_conversation(@conversation)
    raise Rejected if deployment && !deployment.command_current?(data)
    state = VetorialAgent::State.find_or_create_by!(conversation: @conversation)
    # A booking already happened in the calendar: record it even if the turn moved on.
    return state if data['kind'] == 'meeting' && valid_key?(data)

    eligible = if %w[analysis analysis_media].include?(data['kind'])
                 VetorialAgent::Policy.analysis_eligible?(@conversation)
               else
                 VetorialAgent::Policy.allowed?(@conversation) && !state.paused
               end
    raise Rejected unless eligible && version_accepted?(state, data)
    raise ArgumentError unless valid_key?(data)

    state
  end

  # A reply already being delivered survives new messages from the contact; everything else needs the current version.
  def version_accepted?(state, data)
    return state.reply_current?(data['version']) if %w[send typing handoff].include?(data['kind'])

    state.version == data['version']
  end

  def valid_key?(data)
    data['key'].to_s.match?(/\A[a-zA-Z0-9:_-]{1,160}\z/)
  end

  def execute(command, state, data)
    case command.kind
    when 'send'
      enqueue_send(command, data)
    when 'note', 'analysis', 'fields', 'handoff', 'silent'
      internal_action(command, state, data)
    when 'meeting'
      record_meeting(command, state, data)
    when 'typing'
      VetorialAgent::Transport.new(@conversation).typing if ENV['VETORIAL_AGENT_SEND_ENABLED'] == 'true'
      { 'sucesso' => true }
    else
      raise ArgumentError
    end
  end

  def enqueue_send(command, data)
    raise ArgumentError unless data['text'].is_a?(String) && data['text'].length.between?(1, 300)
    raise Rejected unless ENV['VETORIAL_AGENT_SEND_ENABLED'] == 'true'

    count = VetorialAgent::Command.where(conversation: @conversation, kind: 'send').where('created_at > ?', 1.hour.ago).count
    raise Rejected if count > 20

    message = @conversation.messages.create!(
      inbox: @conversation.inbox, sender: bot, source: :imported, message_type: :outgoing, status: :failed, content: data['text'],
      content_attributes: { 'whatsapp_observed' => true, 'vetorial_agent' => command.key }
    )
    VetorialAgent::SendJob.perform_later(command.id)
    { 'sucesso' => true, 'message_id' => message.id }
  end

  def bot
    AgentBot.find(ENV.fetch('VETORIAL_AGENT_BOT_ID'))
  end

  def internal_action(command, state, data)
    fields = (data['fields'] || {}).slice(*FIELDS).reject { |_, value| absent_value?(value) }
    prepare_card(state, fields)
    update_fields(state, fields) if fields.any?
    apply_labels(Array(data['labels']) & LABELS)
    private_note(data['note'], command.key) if data['note'].present?
    if %w[handoff silent].include?(command.kind)
      state.update!(version: state.version + 1, paused: true, reason: command.kind)
      VetorialAgent::Capture.persist(@conversation, state, 'human')
    end
    alert_team(command, data) if command.kind == 'handoff'
    { 'sucesso' => true }
  end

  def card
    VetorialAgent::PipelineCard.new(@conversation)
  end

  def prepare_card(state, fields)
    type = fields['tipo_contato']
    apply_labels([TYPE_LABELS[type]].compact) if type
    return unless (type || state.fields['tipo_contato']) == 'possivel_cliente'

    created = card.items.none? && card.ensure!
    # Facts gathered before the contact was classified belong on the new card.
    scoped_items.find_each { |item| merge_item_fields(item, state, state.fields) } if created && state.fields.any?
    state.save! if created
    qualified = %w[segmento necessidade].all? { |key| fields[key].present? || state.fields[key].present? }
    card.advance(VetorialAgent::PipelineCard::QUALIFYING) if qualified && !card.moved_by_person?
  end

  def record_meeting(command, state, data)
    status = data['status']
    raise ArgumentError unless MEETING_STATUSES.include?(status)

    card.ensure!
    scoped_items.find_each { |item| merge_item_fields(item, state, state.fields) } if state.fields.any?
    state.save!
    if status == 'cancelled'
      remove_meeting_label
      private_note('Reunião cancelada pelo agente a pedido do contato.', command.key)
    else
      at = Time.iso8601(data.fetch('slot').to_s).in_time_zone('America/Sao_Paulo')
      card.advance(VetorialAgent::PipelineCard::BOOKED)
      apply_labels([MEETING_LABEL])
      verb = status == 'booked' ? 'agendada' : 'remarcada'
      private_note("Reunião #{verb} para #{at.strftime('%d/%m/%Y às %Hh%M')} (Google Meet).", command.key)
    end
    { 'sucesso' => true }
  end

  def remove_meeting_label
    @conversation.remove_labels([MEETING_LABEL])
    scoped_items.find_each { |item| item.remove_labels([MEETING_LABEL]) }
  end

  def alert_team(command, data)
    VetorialAgent::Notification.enqueue(@conversation, reason: data['note'].presence || 'Transferência pedida', key: command.key)
  end

  def private_note(text, key)
    @conversation.messages.create!(
      inbox: @conversation.inbox, message_type: :outgoing, private: true, source: :imported, sender: bot, content: text.to_s.first(5000),
      content_attributes: { 'whatsapp_observed' => true, 'vetorial_agent' => key }
    )
  end

  def scoped_items
    card.items
  end

  def apply_labels(labels)
    return if labels.empty?

    @conversation.add_labels(labels)
    scoped_items.find_each { |item| item.add_labels(labels) }
  end

  def update_fields(state, fields)
    raise ArgumentError unless fields.all? { |key, value| valid_field?(key, value) }

    state.fields = state.fields.merge(fields)
    scoped_items.find_each { |item| merge_item_fields(item, state, fields) }
    state.save!
  end

  def absent_value?(value)
    value.nil? || (value.respond_to?(:empty?) && value.empty?)
  end

  def valid_field?(key, value)
    case key
    when 'atendimento_particular' then [true, false].include?(value)
    when 'anos_particular' then value.is_a?(Numeric) && value.between?(0, 100)
    when 'objecoes' then valid_objections?(value)
    when 'tipo_contato' then CONTACT_TYPES.include?(value)
    else value.is_a?(String) && value.length <= 2000
    end
  end

  def valid_objections?(value)
    value.is_a?(Array) && value.length <= 20 && value.all? { |entry| entry.is_a?(String) && entry.length <= 500 }
  end

  def merge_item_fields(item, state, fields)
    item.with_lock do
      old = state.field_values.fetch(item.id, {})
      updates = fields.select { |key, _| item.custom_fields.to_h[key].nil? || item.custom_fields.to_h[key] == old[key] }
      item.update!(custom_fields: item.custom_fields.to_h.merge(updates)) if updates.any?
      state.field_values = state.field_values.merge(item.id => old.merge(updates))
    end
  end

  def media(data)
    attachment = @conversation.attachments.find(data.fetch('attachment_id'))
    raise ArgumentError if attachment.file.blob.byte_size > 20.megabytes

    # Read-only response: never duplicate blobs in command receipts.
    { 'sucesso' => true, 'mime' => attachment.file.blob.content_type, 'base64' => Base64.strict_encode64(attachment.file.download) }
  end
end
