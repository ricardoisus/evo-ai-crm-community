# Quem já conversa com a conta nunca recebe "primeira mensagem" do Social Selling (Ricardo, 10/12/2026).
#
# Ricardo aborda e faz follow-up de muita gente direto pelo app do Instagram, fora da Evo. Antes de qualquer abertura
# (ciclo, SocialSelling::OpenJob, "Enviar agora") e antes de gastar uma triagem, a pessoa é conferida:
#   :direct = tem conversa no Direct (lista lida pelo navegador do homelab, SocialSelling::DirectSync);
#   :evo    = já tem mensagem (recebida ou enviada, não privada) numa conversa desta caixa na Evo.
# Se tiver, o prospect sai da fila com a situação conversa_existente ("Conversa em andamento" na tela), ligado ao
# contato/conversa quando houver. A conversa segue com o agente de IA, que lê o histórico (SocialSelling::HistoryImport).
module SocialSelling::ExistingConversation
  STATUS = 'conversa_existente'.freeze
  # Só quem ainda não foi abordado pelo Social Selling.
  MARKABLE = %w[pendente_triagem triado abordagem_manual sem_janela erro].freeze

  module_function

  def source(setting, prospect)
    username = SocialSellingProspect.normalize(prospect.username)
    return :diagnostic if diagnostic_invitation?(setting, prospect)
    return :direct if SocialSellingDirectThread.exists?(inbox_id: setting.inbox_id, username: username)

    contact = prospect.contact || SocialSelling::Sender.find_contact(setting.inbox, username)
    return unless contact

    conversations = Conversation.where(inbox_id: setting.inbox_id, contact_id: contact.id).select(:id)
    :evo if Message.where(inbox_id: setting.inbox_id, conversation_id: conversations, private: false,
                          message_type: %i[incoming outgoing]).exists?
  end

  def diagnostic_invitation?(setting, prospect, include_in_flight: false)
    statuses = SocialSellingCommentEvent::REPLIED
    statuses = statuses - ['enviando'] unless include_in_flight
    events = SocialSellingCommentEvent.where(inbox_id: setting.inbox_id, status: statuses)
    by_username = events.where(username: prospect.username)
    igsid = prospect.contact&.contact_inboxes&.find_by(inbox_id: setting.inbox_id)&.source_id
    by_username = by_username.or(events.where(igsid: igsid)) if igsid.present?
    by_username.exists?
  end

  # Marca se tiver conversa. Retorna a origem da conversa ou nil. Não mexe em quem já foi abordado.
  def check!(setting, prospect, sender: nil)
    return if prospect.approached_at.present? || !MARKABLE.include?(prospect.status)

    src = source(setting, prospect)
    mark!(setting, prospect, src, sender: sender) if src
    src
  end

  def mark!(setting, prospect, src, sender: nil)
    (sender || SocialSelling::Sender.new(setting)).link(prospect)
    prospect.status = STATUS
    prospect.error_code = nil
    where = {
      direct: 'Já tem conversa no Direct do Instagram',
      evo: 'Já tem mensagens na Evo',
      diagnostic: 'Já tem convite para o diagnóstico no Direct'
    }.fetch(src)
    prospect.add_event(STATUS, "#{where}: nenhuma primeira mensagem; a conversa segue com o histórico")
    prospect.save!
  end

  # Todos os prospects ainda não abordados de uma caixa (depois de ler as conversas do Direct). Retorna quantos.
  def sweep!(setting)
    sender = SocialSelling::Sender.new(setting)
    n = 0
    SocialSellingProspect.where(inbox_id: setting.inbox_id, approached_at: nil, status: MARKABLE).find_each do |p|
      n += 1 if check!(setting, p, sender: sender)
    rescue StandardError => e
      Rails.logger.error("[SocialSelling] conversa existente prospect=#{p.id.to_s.first(8)} #{e.class.name}")
    end
    n
  end
end
