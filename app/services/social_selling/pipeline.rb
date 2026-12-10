# Card do Social Selling no pipeline configurado (Novo Lead -> Qualificação -> Ganho/Perdido). Falha não bloqueia o ciclo.
#
# O card é da conversa quando ela existe; sem conversa (fora do ICP, nunca escreveu) é um card só de contato
# (pipeline_items.conversation_id nulo). Quando a conversa aparece, o card de contato passa a apontar para ela
# (mesma regra de Conversation#promote_lead_card: conversation_id preenchido, contact_id limpo).
module SocialSelling::Pipeline
  STAGES = %w[novo qualificacao ganho perdido].freeze

  module_function

  def move(setting, prospect, stage, notes: nil)
    pipeline_id = setting[:pipeline_id]
    stage_id = (setting[:stage_ids] || {})[stage]
    return if pipeline_id.blank? || stage_id.blank?

    ensure_contact!(prospect) if prospect.conversation_id.blank? && prospect.contact_id.blank?

    item = find_item(pipeline_id, prospect)
    return if item && prospect.pipeline_stage == stage && notes.nil? && !promotable?(item, prospect)

    item = if item
             update_item(item, prospect, stage_id, notes)
           else
             PipelineItem.create!(pipeline_id: pipeline_id, pipeline_stage_id: stage_id, conversation_id: prospect.conversation_id,
                                  contact_id: prospect.contact_id, notes: notes, entered_at: Time.current)
           end
    prospect.pipeline_item_id = item.id
    prospect.pipeline_stage = stage
  rescue StandardError => e
    Rails.logger.warn("[SocialSelling] pipeline falhou #{e.class.name}")
  end

  # Fora do ICP: contato (nome + username do Instagram, sem conversa) e card só de contato direto em Perdido,
  # com o motivo da triagem nas notas.
  def lose(setting, prospect, reason)
    return if setting[:pipeline_id].blank? || (setting[:stage_ids] || {})['perdido'].blank?

    move(setting, prospect, 'perdido', notes: "Social Selling (@#{prospect.username}): #{reason}".first(1000))
  rescue StandardError => e
    Rails.logger.warn("[SocialSelling] card de perdido falhou #{e.class.name}")
  end

  # "Abordar mesmo assim": tira o card de Perdido. Card só de contato (criado pela triagem) sai do funil; a fila
  # aparece só na tela do Social Selling e o card volta em Novo Lead quando a abertura sair.
  def reopen(setting, prospect)
    return unless prospect.pipeline_stage == 'perdido'

    item = PipelineItem.find_by(id: prospect.pipeline_item_id)
    if item.nil? || item.conversation_id.blank?
      item&.destroy!
      prospect.pipeline_item_id = nil
      prospect.pipeline_stage = nil
    else
      move(setting, prospect, 'novo')
    end
  rescue StandardError => e
    Rails.logger.warn("[SocialSelling] reabrir card falhou #{e.class.name}")
  end

  # Contato do prospect: o que já tem conversa na caixa, senão um com o mesmo username, senão um novo (sem conversa).
  def ensure_contact!(prospect)
    return prospect.contact if prospect.contact

    username = prospect.username
    contact = SocialSelling::Sender.find_contact(prospect.inbox, username) ||
              Contact.where("lower(additional_attributes->>'social_instagram_user_name') = ?", username).order(updated_at: :desc).first
    contact ||= Contact.create!(name: prospect.display_name.presence || username,
                                additional_attributes: { 'social_instagram_user_name' => username,
                                                         'social_selling_prospect_id' => prospect.id })
    prospect.contact = contact
  end

  def find_item(pipeline_id, prospect)
    PipelineItem.find_by(id: prospect.pipeline_item_id) ||
      (prospect.conversation_id && PipelineItem.active.find_by(pipeline_id: pipeline_id, conversation_id: prospect.conversation_id)) ||
      (prospect.contact_id && PipelineItem.active.find_by(pipeline_id: pipeline_id, contact_id: prospect.contact_id, conversation_id: nil))
  end

  def promotable?(item, prospect)
    item.conversation_id.blank? && prospect.conversation_id.present?
  end

  def update_item(item, prospect, stage_id, notes)
    attrs = {}
    attrs.merge!(pipeline_stage_id: stage_id, entered_at: Time.current) if item.pipeline_stage_id.to_s != stage_id.to_s
    attrs[:notes] = notes if notes
    attrs.merge!(conversation_id: prospect.conversation_id, contact_id: nil) if promotable?(item, prospect)
    return item if attrs.empty?

    PipelineItem.transaction(requires_new: true) { item.update!(attrs) }
    item
  rescue ActiveRecord::RecordNotUnique
    # a conversa já tem card neste funil: ele assume e o card só de contato (criado pelo Social Selling) sai
    conv_item = PipelineItem.active.find_by(pipeline_id: item.pipeline_id, conversation_id: prospect.conversation_id)
    raise unless conv_item

    item.destroy!
    conv_item.update!(pipeline_stage_id: stage_id, entered_at: Time.current) if conv_item.pipeline_stage_id.to_s != stage_id.to_s
    conv_item
  end
end
