# Cadastro do lead pelo agente do Instagram (Ricardo, 10/12/2026; etapa 10 do Social Selling).
#
# Ferramenta enviar_lead do agente -> POST /public/api/v1/agent_bots/social_lead (Public::Api::V1::AgentBotActionsController)
# -> #register!. Regras:
#   1. Com o WhatsApp (sem e-mail), o cadastro fica guardado e o agente pede o e-mail. A espera é de no máximo
#      EMAIL_WAIT (5 min): sem e-mail até lá, o lead vai ao time comercial (SDR) assim mesmo, por job agendado
#      (SocialSelling::LeadJob) — não depende de nova mensagem. Com e-mail (na ferramenta ou escrito na conversa), vai na hora.
#   2. O envio é o webhook do n8n da Incon (SocialSelling::LeadWebhook): segmento (Semijoias -> Pipeline Semijoias) e a
#      nota estruturada (vira "Anotações" na Clint). A nota é escrita pelo agente só com fatos ditos pela pessoa; a linha
#      "Origem" é garantida aqui.
#   3. Enviado o lead: card do funil do Social Selling em Ganho e a IA desligada na conversa (mesmo mecanismo do
#      interruptor "Atendimento por IA": etiqueta ia-desativada + nota privada). Para a despedida do agente sair, a IA é
#      desligada logo depois da resposta dele (#after_bot_reply, chamado pelo AgentBots::PacedReplyJob) ou, no máximo,
#      DISABLE_FALLBACK depois do envio.
#   4. E-mail que chega depois do envio (a IA já está desligada, então é lido da conversa): atualiza o contato na Clint
#      pelo n8n (acao atualizar_email, busca pelo telefone; não cria lead novo).
# Teste sem tocar a Clint/SDR: contas em social_selling_settings.config['lead_test_usernames'] mandam teste: true.
#
# Estado em conversations.additional_attributes['social_lead'] (gravado por jsonb_set, sem apagar as outras chaves).
# SocialSelling::LeadWatchJob (cron, 1 min) cobre job perdido, e-mail escrito sem a ferramenta e e-mail tardio.
class SocialSelling::LeadHandoff
  KEY = 'social_lead'.freeze
  EMAIL_WAIT = 5.minutes
  DISABLE_FALLBACK = 3.minutes
  LATE_EMAIL_WINDOW = 7.days
  STUCK_AFTER = 5.minutes
  # Novas tentativas (etapa 11, 10/12/2026): ~30 min com espera crescente (1+2+4+8+15), porque os containers do Swarm às
  # vezes travam no TLS com o n8n e Ricardo prefere aceitar a demora. Lead novo só repete quando é certo que a requisição
  # não saiu (SocialSelling::LeadWebhook::Result#retryable); se saiu e a resposta se perdeu (#uncertain), não repete,
  # para não criar dois negócios na Clint, e a nota pede conferência. Gravar o e-mail é seguro de repetir (mesmo valor
  # no mesmo contato), então a atualização tardia insiste em qualquer falha, menos as definitivas (EMAIL_FINAL).
  # Medido em 11/12/2026: de dentro dos containers do Swarm só ~1 em 8 conexões ao n8n da Incon passa do TLS
  # (Net::OpenTimeout; MTU, ver mapa de acessos). Só se repete quando nada saiu, então não duplica: depois das 5
  # primeiras, uma tentativa a cada 5 min por mais 3 h (41 ao todo; perda esperada < 1%).
  DELIVERY_RETRIES = ([1.minute, 2.minutes, 4.minutes, 8.minutes, 15.minutes] + Array.new(36, 5.minutes)).freeze
  EMAIL_RETRIES = DELIVERY_RETRIES.first(5).freeze
  EMAIL_FINAL = %w[dados_invalidos varios_contatos nao_configurado sem_whatsapp].freeze
  EMAIL = /[A-Z0-9._%+\-]+@[A-Z0-9\-]+(?:\.[A-Z0-9\-]+)*\.[A-Z]{2,}/i
  # Respostas do diagnóstico pelo Direct (comentário "venda/vendas"; SocialSelling::Diagnostic::ANSWER_FIELDS): o rótulo do
  # botão escolhido, convertido no valor do Form2026_017 ao montar o POST.
  FIELDS = (%w[nome instagram segmento whatsapp email nota] + SocialSelling::Diagnostic::ANSWER_FIELDS).freeze
  LIMITS = { 'nota' => 4000 }.freeze
  ZONE = 'America/Sao_Paulo'.freeze

  attr_reader :conversation, :now

  def self.state(conversation)
    (conversation.additional_attributes || {})[KEY] || {}
  end

  def self.after_bot_reply(conversation)
    st = state(conversation)
    return unless st['status'] == 'enviado' && st['ai_disabled_at'].blank?

    new(conversation).disable_ai!
  rescue StandardError => e
    Rails.logger.warn("[SocialLead] after_bot_reply falhou #{e.class.name}")
  end

  def initialize(conversation, agent_bot = nil, now: Time.current)
    @conversation = conversation
    @agent_bot = agent_bot
    @now = now
  end

  def agent_bot
    @agent_bot ||= conversation.inbox&.agent_bot_inbox&.agent_bot
  end

  def state
    self.class.state(conversation)
  end

  # ---------- ferramenta do agente ----------
  def register!(raw)
    fields = sanitize(raw)
    reply = nil
    conversation.with_lock do
      st = state
      merged = (st['fields'] || {}).merge(fields)
      if %w[enviado enviando erro].include?(st['status'])
        reply = after_sent_call(st, fields)
        next
      end
      if merged['whatsapp'].blank? && merged['email'].blank?
        reply = { ok: false, status: 'sem_contato', instrucao: 'Peça o WhatsApp com DDD antes de chamar enviar_lead.' }
        next
      end

      if SocialSelling::Diagnostic.active?(conversation)
        missing = SocialSelling::Diagnostic.missing_fields(merged)
        if missing.any?
          reply = { ok: false, status: 'diagnostico_incompleto', campos: missing,
                    instrucao: 'Complete as perguntas pendentes. Chame enviar_lead com todos os dados e os rótulos do roteiro.' }
          next
        end
      end

      first = st['registered_at'].blank?
      st = st.merge('fields' => merged, 'last_call_at' => now.iso8601, 'watch' => true)
      st['registered_at'] ||= now.iso8601
      if merged['email'].present?
        write!(st.merge('status' => 'enviando', 'claimed_at' => now.iso8601))
        SocialSelling::LeadJob.perform_later(conversation.id, 'deliver')
        reply = { ok: true, status: 'enviando',
                  instrucao: 'Cadastro enviado ao time comercial. Agradeça, diga que o gerente de contas chama no WhatsApp ' \
                             'em instantes e encerre sem nova pergunta. Não chame enviar_lead de novo.' }
      else
        st['status'] = 'aguardando_email'
        st['deliver_at'] ||= (now + EMAIL_WAIT).iso8601
        write!(st)
        SocialSelling::LeadJob.set(wait_until: Time.zone.parse(st['deliver_at'])).perform_later(conversation.id, 'deliver') if first
        reply = { ok: true, status: 'aguardando_email',
                  instrucao: 'Cadastro guardado. Agradeça e peça o e-mail para deixar o cadastro confirmado. Se ela mandar ' \
                             'o e-mail, chame enviar_lead de novo só com o email. Se não mandar em 5 minutos, o cadastro ' \
                             'segue sozinho para o time; não insista.' }
      end
    end
    log("registro #{reply[:status]}")
    reply
  end

  # ---------- envio ao n8n ----------
  # reason: 'deliver' (ferramenta com e-mail ou prazo de 5 min) | 'retry' | 'email_na_conversa'.
  def deliver!(reason = 'deliver')
    claimed = nil
    conversation.with_lock do
      st = state
      next unless claimable?(st, reason)

      if st['status'] == 'aguardando_email'
        email = email_in_conversation(Time.zone.parse(st['registered_at'].to_s) - 1.minute)
        due = Time.zone.parse(st['deliver_at'].to_s)
        next if email.nil? && due && now < due - 5.seconds

        st['fields'] = (st['fields'] || {}).merge('email' => email) if email
      end
      claimed = st.merge('status' => 'enviando', 'claimed_at' => now.iso8601, 'attempts' => st['attempts'].to_i + 1,
                         'retry_at' => nil)
      claimed['first_try_at'] ||= now.iso8601
      write!(claimed)
    end
    return unless claimed

    result = SocialSelling::LeadWebhook.new.post(lead_payload(claimed))
    result.ok ? delivered!(claimed, result) : delivery_failed!(claimed, result)
  end

  # ---------- depois do envio ----------
  def disable_ai!
    st = nil
    conversation.with_lock do # despedida do agente e vigia podem chegar juntos: uma nota só
      cur = state
      next if cur['ai_disabled_at'].present?

      st = cur
      write!(cur.merge('ai_disabled_at' => now.iso8601, 'disable_after' => nil))
    end
    return unless st

    AgentBots::ConversationAiSwitch.new(conversation).pause!(agent_bot, note_text: sent_note(st))
    log('ia desligada')
    refresh_watch!
  end

  def update_email!
    st = state
    upd = st['email_update'] || {}
    return unless upd['status'] == 'pendente'
    return if upd['next_try_at'].present? && Time.zone.parse(upd['next_try_at']) > now

    whatsapp = st.dig('fields', 'whatsapp')
    if whatsapp.blank?
      return finish_email_update!(st, upd, 'sem_whatsapp',
                                  "[IA] A pessoa mandou o e-mail #{upd['email']} depois do cadastro, mas o lead foi sem " \
                                  'WhatsApp e não dá para achar o contato na Clint automaticamente. Atualize o e-mail à mão.')
    end

    result = SocialSelling::LeadWebhook.new.post(acao: 'atualizar_email', whatsapp: whatsapp, email: upd['email'],
                                                 conversation_id: conversation.id, teste: test_mode? || nil)
    if result.ok
      prefix = result.body['teste'] ? '[TESTE] ' : ''
      finish_email_update!(st, upd, 'atualizado',
                           "#{prefix}[IA] E-mail recebido depois do cadastro (#{upd['email']}) e atualizado no contato da Clint.")
    elsif EMAIL_FINAL.exclude?(result.code) && (wait = EMAIL_RETRIES[upd['tries'].to_i])
      write!(st.merge('email_update' => upd.merge('tries' => upd['tries'].to_i + 1, 'last_error' => result.code,
                                                  'next_try_at' => (now + wait).iso8601)))
      log("email falhou #{result.code}; nova tentativa em #{wait.inspect}")
    else
      finish_email_update!(st, upd.merge('last_error' => result.code), 'falhou',
                           "[IA] A pessoa mandou o e-mail #{upd['email']} depois do cadastro, mas a atualização na Clint " \
                           "falhou (#{result.code}; #{upd['tries'].to_i + 1} tentativas). Atualize o e-mail à mão.")
    end
  end

  # Cron (SocialSelling::LeadWatchJob): prazo, e-mail escrito sem a ferramenta, desligamento pendente, e-mail tardio.
  def watch!
    st = state
    case st['status']
    when 'aguardando_email'
      due = Time.zone.parse(st['deliver_at'].to_s)
      if email_in_conversation(Time.zone.parse(st['registered_at'].to_s) - 1.minute)
        deliver!('email_na_conversa')
      elsif due.nil? || now >= due
        deliver!('deliver')
      end
    when 'enviando'
      claimed = Time.zone.parse(st['claimed_at'].to_s) || now
      if st['retry_at'].present?
        deliver!('retry') if Time.zone.parse(st['retry_at']) <= now
      elsif st['attempts'].to_i.zero?
        deliver!('deliver') if claimed < now - 1.minute # job do envio perdido
      elsif claimed < now - STUCK_AFTER
        stuck!(st)
      end
    when 'enviado'
      disable_ai! if st['ai_disabled_at'].blank? && st['disable_after'].present? && Time.zone.parse(st['disable_after']) <= now
      detect_late_email!
      update_email!
      refresh_watch!
    end
  end

  private

  def claimable?(st, reason)
    case st['status']
    when 'aguardando_email' then reason != 'retry'
    when 'enviando'
      return st['attempts'].to_i.zero? if reason == 'deliver'

      reason == 'retry' && st['retry_at'].present? && Time.zone.parse(st['retry_at']) <= now + 5.seconds
    else false
    end
  end

  def after_sent_call(st, fields)
    if st['status'] == 'erro'
      return { ok: false, status: 'erro',
               instrucao: 'O envio automático falhou e a equipe foi avisada. Agradeça e diga que o time vai chamar no ' \
                          'WhatsApp; não chame enviar_lead de novo.' }
    end

    email = fields['email']
    if email.present? && st['status'] == 'enviado' && email != st.dig('fields', 'email') && st['email_update'].blank?
      write!(st.merge('email_update' => { 'status' => 'pendente', 'email' => email, 'tries' => 0, 'at' => now.iso8601 },
                      'watch' => true))
      SocialSelling::LeadJob.perform_later(conversation.id, 'update_email')
    end
    { ok: true, status: 'ja_enviado',
      instrucao: 'O cadastro já foi enviado ao time comercial. Agradeça e encerre; não chame enviar_lead de novo.' }
  end

  def sanitize(raw)
    raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
    raw = raw.to_h.stringify_keys
    allowed = SocialSelling::Diagnostic.active?(conversation) ? FIELDS : FIELDS - SocialSelling::Diagnostic::ANSWER_FIELDS
    allowed.each_with_object({}) do |k, out|
      v = raw[k].to_s.strip
      next if v.blank? || %w[null none nil undefined -].include?(v.downcase)

      v = v[EMAIL].to_s.downcase if k == 'email'
      v = nil if k == 'whatsapp' && v.gsub(/\D/, '').length < 10
      out[k] = v.first(LIMITS.fetch(k, 200)) if v.present?
    end
  end

  def write!(st)
    Conversation.where(id: conversation.id)
                .update_all(["additional_attributes = jsonb_set(COALESCE(additional_attributes, '{}'::jsonb), '{#{KEY}}', ?::jsonb, true)",
                             st.to_json])
    conversation.additional_attributes = (conversation.additional_attributes || {}).merge(KEY => st)
    conversation.clear_attribute_changes([:additional_attributes]) # já gravado; with_lock recusa registro "sujo"
    st
  end

  def username
    @username ||= begin
      name = SocialSelling::Diagnostic.state(conversation)['username'].presence
      name ||= conversation.contact&.additional_attributes&.dig('social_instagram_user_name').presence
      name ||= SocialSellingProspect.where(inbox_id: conversation.inbox_id, conversation_id: conversation.id).pick(:username)
      SocialSellingProspect.normalize(name) if name.present?
    end
  end

  def setting
    @setting ||= SocialSellingSetting.find_by(inbox_id: conversation.inbox_id)
  end

  def test_mode?
    return false unless setting && username

    Array(setting[:lead_test_usernames]).map { |u| SocialSellingProspect.normalize(u) }.include?(username)
  end

  def lead_payload(st)
    f = st['fields'] || {}
    nota = f['nota'].to_s.strip
    diagnostic = SocialSelling::Diagnostic.active?(conversation)
    origem = if diagnostic
               SocialSelling::Diagnostic.origin_line(conversation, username)
             else
               "Origem: Instagram Social Selling#{" (@#{username})" if username}"
             end
    nota = [origem, nota].compact_blank.join("\n") unless nota.match?(/\A\s*Origem\s*:/i)
    payload = { nome: f['nome'], instagram: f['instagram'].presence || (username && "@#{username}"), segmento: f['segmento'],
                whatsapp: f['whatsapp'], email: f['email'], nota: nota.first(4000), conversation_id: conversation.id,
                teste: test_mode? || nil }
    # Comentário "venda/vendas": origem própria e respostas no formato do Form2026_017 (o n8n calcula A/B/C/D).
    payload.merge!(SocialSelling::Diagnostic.lead_extras(conversation, f)) if diagnostic
    payload
  end

  def email_in_conversation(since)
    scope = conversation.messages.where(message_type: :incoming, private: false)
    scope = scope.where('created_at >= ?', since) if since
    scope.reorder(created_at: :desc).limit(20).each do |m|
      found = m.content.to_s[EMAIL]
      return found.downcase if found
    end
    nil
  end

  def delivered!(st, result)
    pending_turn = pending_agent_turn?(st)
    done = st.merge('status' => 'enviado', 'sent_at' => now.iso8601, 'email_sent' => st.dig('fields', 'email').present?,
                    'teste' => result.body['teste'] == true, 'retry_at' => nil, 'last_error' => nil,
                    'disable_after' => (now + DISABLE_FALLBACK).iso8601)
    write!(done)
    log("enviado#{' (teste)' if done['teste']}")
    mark_won!
    disable_ai! unless pending_turn
  end

  # O agente ainda vai responder (a ferramenta acabou de ser chamada ou há mensagem da pessoa sem resposta): a IA só é
  # desligada depois dessa resposta (#after_bot_reply) ou no prazo DISABLE_FALLBACK.
  def pending_agent_turn?(st)
    last = conversation.messages.where(private: false, message_type: %i[incoming outgoing]).reorder(created_at: :desc).first
    return true if last&.incoming?

    call = Time.zone.parse(st['last_call_at'].to_s)
    return false if call.nil? || call < now - 2.minutes

    !conversation.messages.where(private: false, message_type: :outgoing, sender_type: 'AgentBot').where('created_at > ?', call).exists?
  end

  def delivery_failed!(st, result)
    attempts = st['attempts'].to_i
    wait = result.retryable ? DELIVERY_RETRIES[attempts - 1] : nil
    if wait
      write!(st.merge('last_error' => result.code, 'retry_at' => (now + wait).iso8601))
      SocialSelling::LeadJob.set(wait: wait).perform_later(conversation.id, 'retry')
      log("falhou #{result.code}; tentativa #{attempts}, próxima em #{wait.inspect}")
      return
    end

    write!(st.merge('status' => 'erro', 'last_error' => result.code, 'retry_at' => nil, 'watch' => false,
                    'uncertain' => result.uncertain))
    if result.uncertain
      private_note("[IA] O envio do lead desta conversa ao time comercial ficou sem confirmação (#{result.code}): ele pode " \
                   'ter chegado. Confira na Clint se o contato chegou antes de enviar à mão. A IA continua ligada.')
    else
      tries = attempts > 1 ? " depois de #{attempts} tentativas em #{elapsed_since_first(st)}" : ''
      private_note("[IA] O lead desta conversa NÃO chegou ao time comercial (erro #{result.code}#{tries}). " \
                   'A IA continua ligada. Envie o contato ao SDR à mão.')
    end
    log("erro #{result.code}#{' (incerto)' if result.uncertain} após #{attempts} tentativa(s)")
  end

  def elapsed_since_first(st)
    first = Time.zone.parse(st['first_try_at'].to_s)
    first ? "#{((now - first) / 60).round} min" : 'cerca de 3,5 h'
  end

  def stuck!(st)
    write!(st.merge('status' => 'erro', 'last_error' => 'sem_resposta_do_envio', 'watch' => false))
    private_note('[IA] O envio do lead desta conversa ao time comercial ficou sem confirmação. Confira na Clint se o ' \
                 'contato chegou antes de enviar à mão.')
  end

  def detect_late_email!
    st = state
    return if st['email_sent'] || st['email_update'].present?

    sent = Time.zone.parse(st['sent_at'].to_s)
    return if sent.nil? || sent < now - LATE_EMAIL_WINDOW

    email = email_in_conversation(sent)
    return unless email

    write!(st.merge('email_update' => { 'status' => 'pendente', 'email' => email, 'tries' => 0, 'at' => now.iso8601 }))
  end

  def finish_email_update!(st, upd, status, note)
    write!(st.merge('email_update' => upd.merge('status' => status, 'done_at' => now.iso8601)))
    private_note(note)
    log("email #{status}")
    refresh_watch!
  end

  # Nada mais a vigiar: IA desligada e (e-mail enviado, e-mail tratado ou janela do e-mail tardio encerrada).
  def refresh_watch!
    st = state
    return unless st['watch']

    sent = Time.zone.parse(st['sent_at'].to_s)
    email_done = st['email_sent'] || %w[atualizado falhou sem_whatsapp].include?(st.dig('email_update', 'status')) ||
                 (sent && sent < now - LATE_EMAIL_WINDOW)
    write!(st.merge('watch' => false)) if st['ai_disabled_at'].present? && email_done
  end

  def mark_won!
    return unless setting && setting[:pipeline_id].present?

    prospect = SocialSellingProspect.find_by(inbox_id: conversation.inbox_id, conversation_id: conversation.id) ||
               (username && SocialSellingProspect.find_by(inbox_id: conversation.inbox_id, username: username))
    if prospect
      prospect.conversation_id ||= conversation.id
      prospect.contact_id ||= conversation.contact_id
      prospect.status = 'ganho'
      prospect.outcome = 'ganho'
      prospect.add_event('ganho', 'Lead enviado ao time comercial (SDR) pelo agente')
      SocialSelling::Pipeline.move(setting, prospect, 'ganho')
      prospect.save!
    else
      won_card_without_prospect
    end
  rescue StandardError => e
    log("ganho falhou #{e.class.name}")
  end

  def won_card_without_prospect
    stage_id = (setting[:stage_ids] || {})['ganho']
    return if stage_id.blank?

    item = PipelineItem.active.find_by(pipeline_id: setting[:pipeline_id], conversation_id: conversation.id)
    if item
      item.update!(pipeline_stage_id: stage_id, entered_at: now) if item.pipeline_stage_id.to_s != stage_id.to_s
    else
      PipelineItem.create!(pipeline_id: setting[:pipeline_id], pipeline_stage_id: stage_id, conversation: conversation,
                           contact: conversation.contact, entered_at: now)
    end
  end

  def sent_note(st)
    f = st['fields'] || {}
    at = Time.zone.parse(st['sent_at'].to_s)&.in_time_zone(ZONE)&.strftime('%d/%m %H:%M')
    email = f['email'].presence || 'não informado em 5 min (se chegar depois, atualizo a Clint)'
    lines = ["#{'[TESTE] ' if st['teste']}[IA] Lead enviado ao time comercial (SDR) às #{at}.",
             "WhatsApp: #{f['whatsapp'].presence || 'não informado'}, e-mail: #{email}, segmento: #{f['segmento'].presence || 'não informado'}",
             "A IA foi desligada nesta conversa (etiqueta #{AgentBots::ConversationAiSwitch::LABEL}). " \
             'Para religar, use o interruptor "Atendimento por IA".']
    lines << "Anotações enviadas:\n#{lead_payload(st)[:nota]}" if lead_payload(st)[:nota].present?
    lines.join("\n")
  end

  def private_note(content)
    conversation.messages.create!(inbox: conversation.inbox, message_type: :outgoing, private: true, content: content,
                                  sender: agent_bot)
  rescue StandardError => e
    log("nota falhou #{e.class.name}")
  end

  def log(text)
    Rails.logger.info("[SocialLead] conversa=#{conversation.id.to_s.first(8)} #{text}")
  end
end
