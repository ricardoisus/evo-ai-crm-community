# Histórico do Direct antes do agente responder (Ricardo, 10/12/2026).
#
# Ricardo aborda gente à mão pelo app do Instagram; quando a pessoa responde, a Evo cria uma conversa nova só com a
# resposta dela e o agente respondia como se fosse o primeiro contato. Agora, numa caixa com Social Selling e o navegador
# do homelab configurado, a PRIMEIRA mensagem recebida de uma conversa sem mensagens na Evo fica retida (hold?) e
# SocialSelling::HistoryImportJob:
#   1. pede ao navegador o histórico da conversa no Direct (GET /threads/<username>?thread_key=&limit=50: abre a conversa
#      sem digitar nada);
#   2. grava na conversa da Evo as mensagens anteriores que ela não tem (source imported: nada é enviado, nenhum
#      webhook/automação dispara; content_attributes.social_selling_history) — aparecem na tela, na ordem;
#   3. acrescenta cada uma, em ordem, à sessão do agente no processor (AgentBots::SessionSyncService, a mesma memória que o
#      agente lê a cada turno: autor user = a pessoa, model = a conta);
#   4. só então entrega ao agente a(s) mensagem(ns) retida(s).
# Navegador ocupado ou homelab fora (01–05 h): tenta de novo em RETRY_WAITS (~3,5 min no total). Sem histórico depois disso
# (ou sessão do Instagram bloqueada): entrega mesmo assim, com uma nota na sessão do agente dizendo que pode haver
# conversa anterior no Direct que não foi carregada (não tratar como primeiro contato). Uma retenção esquecida (job
# perdido) expira em STALE_AFTER e a mensagem segue normalmente.
# Estado em conversation.additional_attributes['social_selling_history'].
module SocialSelling::HistoryImport
  KEY = 'social_selling_history'.freeze
  RETRY_WAITS = [20.seconds, 60.seconds, 120.seconds].freeze
  STALE_AFTER = 10.minutes
  LIMIT = 50
  MATCH_WINDOW = 10.minutes # mesma mensagem na Evo e no Direct (relógios e atraso do webhook)
  FALLBACK_NOTE = '[Nota do sistema] Esta pessoa pode já ter conversado com a conta pelo Direct do Instagram antes desta ' \
                  'conversa (abordagem ou follow-up feitos à mão no app), mas o histórico não pôde ser carregado agora. ' \
                  'Não trate como primeiro contato: responda ao que ela disse e, se fizer sentido, retome a conversa.'.freeze

  module_function

  def setting_for(inbox_id)
    setting = SocialSellingSetting.find_by(inbox_id: inbox_id)
    return unless setting && setting[:history_import_enabled] && SocialSelling::Gateway.configured?(setting)

    setting
  end

  def username_for(conversation)
    contact = conversation.contact
    name = contact&.additional_attributes&.dig('social_instagram_user_name').presence
    name ||= SocialSellingProspect.where(inbox_id: conversation.inbox_id, contact_id: contact&.id).pick(:username)
    SocialSellingProspect.normalize(name) if name.present?
  end

  def state(conversation)
    (conversation.additional_attributes || {})[KEY] || {}
  end

  def write_state(conversation, st)
    attrs = (conversation.additional_attributes || {}).merge(KEY => st)
    conversation.update_columns(additional_attributes: attrs) # sem callbacks/eventos: é só controle interno
    conversation.additional_attributes = attrs
  end

  # Retém a mensagem (true) se ela abre uma conversa sem histórico na Evo, ou se a importação desta conversa ainda roda.
  def hold?(agent_bot, message, method_name)
    return false unless method_name == 'message_created' && message.incoming? && !message.private?

    conversation = message.conversation
    return false unless conversation && setting_for(conversation.inbox_id) && username_for(conversation)

    enqueue = false
    held = conversation.with_lock do
      st = state(conversation)
      if st['status'] == 'pendente' && Time.zone.parse(st['started_at'].to_s).to_i > STALE_AFTER.ago.to_i
        write_state(conversation, st.merge('held' => Array(st['held']) | [message.id]))
        true
      elsif st['status'].blank? && first_message?(conversation, message)
        write_state(conversation, { 'status' => 'pendente', 'started_at' => Time.current.iso8601, 'held' => [message.id],
                                    'agent_bot_id' => agent_bot.id, 'attempts' => 0 })
        enqueue = true
      else
        write_state(conversation, st.merge('status' => 'expirado')) if st['status'] == 'pendente'
        false
      end
    end
    SocialSelling::HistoryImportJob.perform_later(conversation.id) if enqueue
    held
  rescue StandardError => e
    Rails.logger.error("[SocialSelling] histórico (retenção) conversa=#{message.conversation_id.to_s.first(8)} #{e.class.name}")
    false
  end

  # Primeira mensagem da pessoa numa conversa que pode não ter o começo do Direct (11/12/2026): conversa vazia, ou só
  # com mensagens nossas que não começam pela abertura do próprio Social Selling. Caso real: follow-up pelo navegador
  # de uma conversa antiga do Direct; o eco do follow-up cria a conversa na Evo, e sem isto o agente responderia sem o
  # que foi conversado antes. Abertura do Social Selling como primeira mensagem = a Evo já tem o começo; não retém.
  def first_message?(conversation, message)
    others = conversation.messages.where(private: false, message_type: %i[incoming outgoing]).where.not(id: message.id)
    return true unless others.exists?
    return false if others.where(message_type: :incoming).exists? || others.where(source: :imported).exists?

    !starts_with_opening?(conversation, others.reorder(:created_at).first)
  end

  def starts_with_opening?(conversation, first)
    return true if (first.content_attributes || {})['social_selling_opening']

    username = username_for(conversation)
    opening = username && SocialSellingProspect.where(inbox_id: conversation.inbox_id, username: username)
                                               .where.not(approached_at: nil).pick(:opening_message)
    opening.present? && norm(first.content) == norm(opening)
  end

  # Importa o histórico de `data` (resposta do gateway) na conversa e na sessão do agente. Retorna quantas mensagens.
  def import!(conversation, data, sync_session: true)
    contact = conversation.contact
    evo = conversation.messages.where(private: false, message_type: %i[incoming outgoing]).includes(:attachments).to_a
    first_evo_at = evo.map(&:created_at).min
    created = []
    Array(data['messages']).each do |m|
      sent_at = (Time.zone.parse(m['sent_at'].to_s) rescue nil)
      text = m['text'].to_s.strip
      next if sent_at.nil? || text.blank?
      next if first_evo_at && sent_at >= first_evo_at - 1.second # da primeira mensagem da Evo em diante, a Evo já tem
      next if conversation.messages.exists?(source_id: "ig_direct:#{m['id']}")
      next if evo.any? { |e| same_message?(e, m, sent_at, text) }

      incoming = m['direction'] == 'entrada'
      created << conversation.messages.create!(
        inbox_id: conversation.inbox_id, message_type: incoming ? :incoming : :outgoing, sender: incoming ? contact : nil,
        content: text.first(4000), source: :imported, status: :sent, source_id: "ig_direct:#{m['id']}".first(255),
        created_at: sent_at, updated_at: sent_at,
        content_attributes: { 'social_selling_history' => true, 'ig_direct_kind' => m['kind'].to_s.first(30) }
      )
    end
    if sync_session
      sync = AgentBots::SessionSyncService.new(conversation)
      created.each { |msg| sync.add_message_event(msg) }
    end
    created.size
  end

  def same_message?(evo_msg, m, sent_at, text)
    return false unless (evo_msg.incoming? ? 'entrada' : 'saida') == m['direction']
    return false unless (evo_msg.created_at - sent_at).abs <= MATCH_WINDOW
    return evo_msg.attachments.any?(&:audio?) if m['kind'] == 'audio'

    norm(evo_msg.content) == norm(text)
  end

  def norm(text)
    text.to_s.downcase.gsub(/\s+/, ' ').strip
  end

  # Nota na sessão do agente quando o histórico não pôde ser lido.
  def add_fallback_note(conversation)
    note = conversation.messages.new(inbox_id: conversation.inbox_id, message_type: :incoming, content: FALLBACK_NOTE,
                                     created_at: Time.current - 1.second)
    AgentBots::SessionSyncService.new(conversation).add_message_event(note)
  end
end
