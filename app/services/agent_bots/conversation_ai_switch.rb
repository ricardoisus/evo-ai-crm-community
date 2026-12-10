# Liga/desliga o agente de IA nativo numa conversa (Ricardo, 10/12/2026): o mesmo interruptor "Atendimento por IA" da
# Vetorial, para caixas com agente nativo (sem implantação VetorialAgent), pelo mecanismo que já existe — a etiqueta
# ia-desativada, que está em agent_bot_inboxes.ignored_label_ids (o agente ignora a conversa) e é a mesma usada pelo vigia
# de falhas (AgentBots::FailureWatchService) e pelo Social Selling. Desligar = pôr a etiqueta; religar = tirar.
# Cada mudança deixa uma nota privada na conversa.
class AgentBots::ConversationAiSwitch
  LABEL = AgentBots::FailureWatchService::DEFAULT_LABEL

  attr_reader :conversation

  def self.available?(conversation)
    abi = conversation.inbox&.agent_bot_inbox
    abi.present? && abi.agent_bot_id.present?
  end

  def initialize(conversation)
    @conversation = conversation
  end

  def agent_bot_inbox
    conversation.inbox.agent_bot_inbox
  end

  def paused?
    conversation.label_list.to_a.map(&:downcase).include?(label_title.downcase)
  end

  def label_title
    abi = agent_bot_inbox
    cfg = abi && AgentBots::FailureWatchService.config_for(agent_bot: abi.agent_bot, agent_bot_inbox: abi)
    (cfg.is_a?(Hash) && cfg['label'].presence) || LABEL
  end

  def data
    { version: 0, paused: paused?, reason: paused? ? 'ia_desativada' : nil, eligible: true, native: true,
      mode: agent_bot_inbox&.active? ? 'all' : 'off', health: 'healthy', revision: nil, label: label_title }
  end

  # note_text: nota própria de quem desliga (ex.: lead enviado ao time pelo Social Selling); padrão = nota do interruptor.
  def pause!(actor, note_text: nil)
    return data if paused?

    ensure_label!
    conversation.add_labels([label_title])
    note(actor, note_text.presence ||
                "[IA] Atendimento por IA DESLIGADO nesta conversa por #{actor&.name.presence || 'alguém da equipe'} " \
                "(etiqueta #{label_title}). O agente não responde até a IA ser religada.")
    data
  end

  def resume!(actor, clear_assignee: false)
    if paused?
      title = label_title.downcase
      conversation.update_labels(conversation.label_list.to_a.reject { |l| l.downcase == title })
      note(actor, "[IA] Atendimento por IA RELIGADO nesta conversa por #{actor&.name.presence || 'alguém da equipe'}.")
    end
    conversation.update!(assignee_id: nil) if clear_assignee && conversation.assignee_id.present?
    conversation.reload
    data
  end

  private

  def ensure_label!
    label = Label.find_by(title: label_title) ||
            Label.create!(title: label_title, color: '#DC2626', show_on_sidebar: true,
                          description: 'IA desativada nesta conversa (vigia de falhas ou humano). Remova para reativar.')
    abi = agent_bot_inbox
    return unless abi && !Array(abi.ignored_label_ids).map(&:to_s).include?(label.id.to_s)

    abi.update!(ignored_label_ids: Array(abi.ignored_label_ids) + [label.id.to_s])
  end

  def note(actor, content)
    conversation.messages.create!(inbox: conversation.inbox, message_type: :outgoing, private: true, content: content,
                                  sender: actor)
  rescue StandardError => e
    Rails.logger.warn("[ConversationAiSwitch] nota falhou #{e.class.name}")
  end
end
