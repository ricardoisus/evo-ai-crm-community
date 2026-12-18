# Copies WhatsApp history that only the provider (Evolution) holds into the CRM, so the agent
# reads the whole conversation. Rows are inserted without callbacks on purpose: no capture
# event, pause, automation, webhook, notification or send is triggered, and the conversation
# itself (activity, status, read state) is left untouched. Idempotent by provider message id.
class VetorialAgent::HistoryImport
  Result = Struct.new(:conversation_id, :provider, :existing, :created, :empty, keyword_init: true)

  SKIPPED_TYPES = %w[reactionMessage protocolMessage senderKeyDistributionMessage messageContextInfo
                     pollUpdateMessage editedMessage].freeze
  WRAPPERS = %w[ephemeralMessage viewOnceMessage viewOnceMessageV2 documentWithCaptionMessage editedMessage].freeze

  def initialize(conversation, records)
    @conversation = conversation
    @records = records
  end

  def self.jids(phone)
    digits = phone.to_s.gsub(/\D/, '')
    return ["#{digits}@s.whatsapp.net"] unless digits.start_with?('55') && digits.length.between?(12, 13)

    ddd = digits[2, 2]
    tail = digits[-8..]
    ["55#{ddd}9#{tail}@s.whatsapp.net", "55#{ddd}#{tail}@s.whatsapp.net"]
  end

  def self.fetch(conversation)
    transport = VetorialAgent::Transport.new(conversation)
    records = jids(conversation.contact.phone_number).flat_map { |jid| fetch_chat(transport, jid) }
    records.uniq { |record| record.dig('key', 'id') }
  end

  def self.fetch_chat(transport, jid)
    records = []
    1.upto(200) do |page|
      data = transport.find_messages(jid, page: page)
      records.concat(Array(data['records']))
      break if page >= data['pages'].to_i
    end
    records
  end

  def call(dry_run: false)
    usable = @records.select { |record| record.dig('key', 'id').present? && SKIPPED_TYPES.exclude?(record['messageType']) }
    known = known_ids(usable)
    rows, empty = build_rows(usable.reject { |record| known.include?(record.dig('key', 'id')) })
    Message.insert_all(rows) if rows.any? && !dry_run # rubocop:disable Rails/SkipsModelValidations
    Result.new(conversation_id: @conversation.id, provider: usable.size, existing: known.size, created: rows.size, empty: empty)
  end

  private

  def known_ids(records)
    ids = records.map { |record| record.dig('key', 'id') }
    Message.unscoped.where(inbox_id: @conversation.inbox_id, source_id: ids).pluck(:source_id).to_set
  end

  def build_rows(records)
    ties = Hash.new(0)
    rows = []
    empty = 0
    records.sort_by { |record| record['messageTimestamp'].to_i }.each do |record|
      text, media_unavailable = describe(record['message'])
      if text.blank?
        empty += 1
      else
        rows << row(record, text, media_unavailable, ties)
      end
    end
    [rows, empty]
  end

  def sender
    @sender ||= User.where(type: 'SuperAdmin').first || User.first
  end

  def row(record, text, media_unavailable, ties) # rubocop:disable Metrics/AbcSize
    from_me = record.dig('key', 'fromMe') == true
    second = record['messageTimestamp'].to_i
    # Same-second messages keep the provider order through a growing microsecond offset.
    at = Time.zone.at(second) + ((ties[second] += 1).to_f / 1_000_000)
    {
      content: text, processed_message_content: text, inbox_id: @conversation.inbox_id, conversation_id: @conversation.id,
      message_type: Message.message_types[from_me ? :outgoing : :incoming], source: Message.sources[:imported],
      source_id: record.dig('key', 'id'), sender_type: from_me ? 'User' : 'Contact',
      sender_id: from_me ? sender&.id : @conversation.contact_id, status: Message.statuses[:sent],
      content_type: Message.content_types[:text], private: false, created_at: at, updated_at: at,
      content_attributes: { external_created_at: second, history_import: true, evolution_message_type: record['messageType'],
                            media_unavailable: media_unavailable || nil }.compact
    }
  end

  # [text, media_unavailable]. Media has no effect-free import here, so a marker keeps the turn visible.
  def describe(message)
    message = unwrap(message)
    return [nil, false] if message.blank?

    text = message['conversation'] || message.dig('extendedTextMessage', 'text')
    return [text, false] if text.present?

    marker(message)
  end

  def unwrap(message)
    message = message.to_h
    while (key = WRAPPERS.find { |name| message[name].present? })
      message = message.dig(key, 'message') || message[key]
    end
    message
  end

  # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
  def marker(message)
    if (m = message['imageMessage'])
      ["[imagem#{caption(m)}]", true]
    elsif (m = message['videoMessage'])
      ["[vídeo#{caption(m)}]", true]
    elsif message['audioMessage']
      ['[áudio não importado]', true]
    elsif (m = message['documentMessage'])
      ["[documento: #{m['fileName'] || m['title']}#{caption(m)}]", true]
    elsif message['stickerMessage']
      ['[figurinha]', false]
    elsif (m = message['contactMessage'])
      ["[contato: #{m['displayName']}]", false]
    elsif message['locationMessage']
      ['[localização]', false]
    else
      [interactive_text(message), false]
    end
  end
  # rubocop:enable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity

  def caption(media)
    media['caption'].present? ? " — #{media['caption']}" : ''
  end

  def interactive_text(message)
    message.dig('buttonsResponseMessage', 'selectedDisplayText') ||
      message.dig('templateButtonReplyMessage', 'selectedDisplayText') ||
      message.dig('listResponseMessage', 'title') ||
      message.dig('interactiveMessage', 'body', 'text') ||
      message.dig('buttonsMessage', 'contentText') ||
      message.dig('templateMessage', 'hydratedTemplate', 'hydratedContentText') ||
      message.dig('listMessage', 'description')
  end
end
