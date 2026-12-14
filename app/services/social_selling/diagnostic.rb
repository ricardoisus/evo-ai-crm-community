# Modo diagnóstico do agente do Instagram (Incon, 10/12/2026): conversa aberta pelo botão da resposta privada a um
# comentário "venda/vendas" (SocialSelling::CommentTrigger). O agente faz as perguntas do Form2026_017 com botões de
# resposta rápida; o CRM converte a marcação do agente, manda as imagens, faz um lembrete e completa o lead.
#
# Estado em conversations.additional_attributes['social_diagnostico'] (jsonb_set, sem apagar as outras chaves):
#   { 'event_id', 'comment_id', 'media_id', 'ad_id', 'comment_text', 'username', 'started_at', 'reminded_at' }
#
# Marcação na saída do agente (prompt-agente-instagram-diagnostico-v1.md), numa linha própria da mensagem:
#   [opções: Marca de semijoias | Outro segmento]   -> botões de resposta rápida (até 13, rótulo até 20 caracteres)
#   [imagem: apresentacao]                          -> anexa a imagem (apresentacao, depoimento1, depoimento2)
# A linha some do texto; a pessoa nunca vê a marcação. Tocar num botão chega como texto normal (o rótulo).
module SocialSelling::Diagnostic
  KEY = 'social_diagnostico'.freeze
  ORIGIN = 'Form2026_021--Comentario_Vendas_Instagram'.freeze
  FORM_NAME = '[Comentário Instagram] | Form2026_017 | SEMI Pontuação'.freeze
  FORM_ID = 'PWQ8i6hK-instagram-comentario'.freeze
  OPTIONS_LINE = /^[ \t]*\[\s*op[cç](?:õ|o)es\s*:\s*(?<list>[^\]\n]+)\]\s*$/i
  IMAGE_LINE = /^[ \t]*\[\s*imagem\s*:\s*(?<key>[a-z0-9_-]+)\s*\]\s*$/i
  IMAGES = {
    'apresentacao' => 'apresentacao.jpg', 'depoimento1' => 'depoimento1.jpg', 'depoimento2' => 'depoimento2.jpg'
  }.freeze
  IMAGE_DIR = Rails.public_path.join('social_selling/diagnostico')
  MAX_QUICK_REPLIES = 13
  QUICK_REPLY_LIMIT = 20

  # Perguntas e valores do Form2026_017, iguais aos de Incon/implementacao/triagem-whatsapp-2026-12-07/roteiro.json
  # (o n8n calcula A/B/C/D por esses valores). 'labels' = rótulos dos botões do Direct + rótulos do WhatsApp + sinônimos.
  QUESTIONS = {
    'marca' => {
      'campo' => 'Você possui uma marca de semijoias ou trabalha em outro segmento?',
      'opcoes' => [
        { 'valor' => 'Tenho uma marca de semijoias', 'labels' => ['Marca de semijoias', 'semijoias', 'tenho marca de semijoias'] },
        { 'valor' => 'Trabalho em outro segmento', 'labels' => ['Outro segmento', 'outro'] }
      ]
    },
    'outro_segmento' => {
      'campo' => 'Qual é o principal segmento da sua empresa?',
      'opcoes' => [
        { 'valor' => 'Lingerie / moda íntima', 'labels' => ['Lingerie', 'Lingerie / moda íntima', 'moda íntima'] },
        { 'valor' => 'Moda / vestuário', 'labels' => ['Moda', 'Moda / vestuário', 'vestuário', 'roupas'] },
        { 'valor' => 'Cosméticos e perfumaria', 'labels' => ['Cosméticos', 'Cosméticos e perfumaria', 'perfumaria'] },
        { 'valor' => 'Cama, mesa e banho', 'labels' => ['Cama, mesa e banho'] },
        { 'valor' => 'Calçados e acessórios', 'labels' => ['Calçados e acessórios', 'calçados'] },
        { 'valor' => 'Alimentos e bebidas', 'labels' => ['Alimentos e bebidas'] },
        { 'valor' => 'Seguros / serviços', 'labels' => ['Seguros / serviços', 'serviços'] },
        { 'valor' => 'Outro segmento', 'labels' => ['Outro', 'Outro segmento'] }
      ]
    },
    'segmento_texto' => { 'campo' => 'Qual é o segmento da sua empresa?', 'livre' => true },
    'posicao' => {
      'campo' => 'Qual é a sua posição na marca?',
      'opcoes' => [
        { 'valor' => 'Sou dono(a) ou sócio(a) da marca',
          'labels' => ['Dono(a) ou sócio(a)', 'dono', 'dona', 'sócio', 'sócia', 'proprietária', 'proprietário'] },
        { 'valor' => 'Sou franqueado(a) de uma marca', 'labels' => ['Franqueado(a)', 'franqueado', 'franqueada'] },
        { 'valor' => 'Sou representante ou revendedor(a) de uma marca', 'labels' => %w[Representante revendedor revendedora] },
        { 'valor' => 'Não tenho marca nem franquia', 'labels' => ['Não tenho marca'] }
      ]
    },
    'consignacao' => {
      'campo' => 'Você trabalha com revendedoras em consignação?',
      'opcoes' => [
        { 'valor' => 'Sim, trabalho com revendedoras em consignação', 'labels' => ['Sim, já trabalho', 'sim'] },
        { 'valor' => 'Não, mas quero começar agora nesse modelo', 'labels' => ['Quero começar', 'Quero começar agora'] },
        { 'valor' => 'Eu não tenho interesse', 'labels' => ['Não tenho interesse', 'não'] }
      ]
    },
    'estoque' => {
      'campo' => 'Qual valor de venda total que você tem em estoque?',
      'opcoes' => [
        { 'valor' => 'Tenho de R$0 a R$15 mil em estoque para venda', 'labels' => ['Até R$15 mil', 'R$0 a R$15 mil'] },
        { 'valor' => 'Tenho de R$15.001 a R$30 mil em estoque para venda', 'labels' => ['R$15 a 30 mil', 'R$15.001 a R$30 mil'] },
        { 'valor' => 'Tenho de R$30.001 a R$50 mil em estoque para venda', 'labels' => ['R$30 a 50 mil', 'R$30.001 a R$50 mil'] },
        { 'valor' => 'Tenho de R$50.001 a R$75 mil em estoque para venda', 'labels' => ['R$50 a 75 mil', 'R$50.001 a R$75 mil'] },
        { 'valor' => 'Tenho de R$75.001 a R$100 mil em estoque para venda', 'labels' => ['R$75 a 100 mil', 'R$75.001 a R$100 mil'] },
        { 'valor' => 'Tenho acima de R$100 mil em estoque para venda', 'labels' => ['Acima de R$100 mil'] }
      ]
    },
    'capacidade' => {
      'campo' => 'Hoje sua empresa possui estoque para captar quantos consultores por mês?',
      'opcoes' => [
        { 'valor' => 'No máximo 10 consultores novos por mês', 'labels' => ['Até 10 por mês', 'No máximo 10 por mês'] },
        { 'valor' => 'Entre 10 a 20 consultores novos por mês', 'labels' => ['10 a 20 por mês', 'Entre 10 a 20 por mês'] },
        { 'valor' => 'Entre 20 a 50 consultores novos por mês', 'labels' => ['20 a 50 por mês', 'Entre 20 a 50 por mês'] },
        { 'valor' => 'Entre 50 e 75 consultores novos por mês', 'labels' => ['50 a 75 por mês', 'Entre 50 e 75 por mês'] },
        { 'valor' => 'Entre 75 e 100 consultores novos por mês', 'labels' => ['75 a 100 por mês', 'Entre 75 e 100 por mês'] },
        { 'valor' => 'Acima de 100 consultores novos por mês', 'labels' => ['Acima de 100 por mês'] }
      ]
    }
  }.freeze
  ANSWER_FIELDS = QUESTIONS.keys.freeze
  NAME_FIELD = 'Qual o seu nome?'.freeze
  EMAIL_FIELD = 'O seu melhor e-mail?'.freeze
  PHONE_FIELD = 'E qual o seu WhatsApp com DDD?'.freeze

  module_function

  def state(conversation)
    (conversation&.additional_attributes || {})[KEY] || {}
  end

  def active?(conversation)
    state(conversation)['started_at'].present?
  end

  # source: 'comentario' (botão da resposta privada) ou 'story' (resposta ao Story, SocialSelling::StoryTrigger).
  # restart: recomeça do zero (sem started_at/reminded_at da sequência anterior). story_url: mídia do Story quando a Meta
  # não manda o id (não entra em publicacao_id, que fica reservado a identificadores).
  def start!(conversation, event, source: 'comentario', restart: false, story_url: nil)
    st = (restart ? {} : state(conversation)).merge(
      'event_id' => event.id, 'comment_id' => event.comment_id, 'media_id' => event.media_id, 'ad_id' => event.ad_id,
      'comment_text' => event.text, 'username' => event.username, 'source' => source
    )
    st['story_url'] = story_url if story_url.present?
    st['started_at'] ||= Time.current.iso8601
    write!(conversation, st)
  end

  def write!(conversation, st)
    Conversation.where(id: conversation.id)
                .update_all(["additional_attributes = jsonb_set(COALESCE(additional_attributes, '{}'::jsonb), '{#{KEY}}', ?::jsonb, true)",
                             st.to_json])
    conversation.additional_attributes = (conversation.additional_attributes || {}).merge(KEY => st)
    conversation.clear_attribute_changes([:additional_attributes])
    st
  end

  # ---------- marcação do agente ----------
  # => { text:, quick_replies: [rótulos], images: [chaves] }
  def parse(content)
    text = content.to_s
    quick = []
    images = []
    text = text.gsub(OPTIONS_LINE) do
      quick.concat(Regexp.last_match[:list].split('|').map { |l| l.strip.first(QUICK_REPLY_LIMIT).strip }.compact_blank)
      ''
    end
    text = text.gsub(IMAGE_LINE) do
      key = Regexp.last_match[:key].downcase
      images << key if IMAGES.key?(key)
      ''
    end
    { text: text.gsub(/\n{3,}/, "\n\n").strip, quick_replies: quick.uniq.first(MAX_QUICK_REPLIES), images: images.uniq }
  end

  def markup?(content)
    content.to_s.match?(OPTIONS_LINE) || content.to_s.match?(IMAGE_LINE)
  end

  # Anexos locais (as imagens vêm com o CRM, não dependem de URL pública).
  def attach_images(message, keys)
    Array(keys).each do |key|
      file = IMAGES[key] && IMAGE_DIR.join(IMAGES[key])
      next unless file && File.exist?(file)

      message.attachments.new(file_type: :image,
                              file: { io: File.open(file, 'rb'), filename: IMAGES[key], content_type: 'image/jpeg' })
    end
    message
  end

  # Parâmetro quick_replies da API de mensagens do Instagram.
  def quick_replies_param(labels)
    Array(labels).first(MAX_QUICK_REPLIES).each_with_index.map do |label, i|
      { content_type: 'text', title: label.to_s.first(QUICK_REPLY_LIMIT), payload: "ssq:#{i}:#{label.to_s.first(QUICK_REPLY_LIMIT)}" }
    end
  end

  # ---------- respostas no formato Form2026_017 ----------
  def normalize(text)
    I18n.transliterate(text.to_s).downcase.gsub(/[^a-z0-9$]+/, ' ').strip
  end

  # Rótulo do botão (ou resposta digitada já interpretada pelo agente) -> valor do formulário.
  def answer_value(question, raw)
    q = QUESTIONS[question]
    raw = raw.to_s.strip
    return if q.nil? || raw.blank?
    return raw.first(200) if q['livre']

    target = normalize(raw)
    found = q['opcoes'].find { |o| ([o['valor']] + o['labels']).any? { |l| normalize(l) == target } }
    found&.fetch('valor')
  end

  # Quem digita "joias" ou "semijoias" como segmento (ex.: gerente de loja de revenda, quem compra de fornecedores) é
  # do segmento de semijoias: o n8n só escolhe o pipeline e a pontuação de semijoias com a resposta de marca de semijoias.
  # Caso real de 13/12/2026 (Débora e Jailson): foram para o pipeline Consignado como "outro segmento".
  SEMIJOIAS_TEXT = /joia/
  SEMIJOIAS_LABEL = 'Marca de semijoias'.freeze

  def semijoias_text?(fields)
    %w[segmento_texto outro_segmento].any? { |key| normalize(fields[key]).match?(SEMIJOIAS_TEXT) }
  end

  def canonical(fields)
    fields = fields.to_h.stringify_keys
    return fields unless answer_value('marca', fields['marca']) == 'Trabalho em outro segmento' && semijoias_text?(fields)

    fields.merge('marca' => SEMIJOIAS_LABEL).except('outro_segmento', 'segmento_texto')
  end

  def required_fields(fields)
    fields = canonical(fields)
    required = %w[nome whatsapp marca posicao consignacao]
    segment = answer_value('outro_segmento', fields['outro_segmento'])
    other_brand = answer_value('marca', fields['marca']) == 'Trabalho em outro segmento'
    required << 'outro_segmento' if other_brand
    required << 'segmento_texto' if other_brand && segment == 'Outro segmento'
    required << (other_brand && segment == 'Lingerie / moda íntima' ? 'capacidade' : 'estoque')
  end

  def missing_fields(fields)
    fields = canonical(fields)
    required_fields(fields).reject do |key|
      QUESTIONS.key?(key) ? answer_value(key, fields[key]).present? : fields[key].present?
    end
  end

  # Respostas do agente ({ 'marca' => 'Marca de semijoias', ... }) -> { título da pergunta => valor }.
  def answers(fields)
    fields = canonical(fields)
    out = {}
    out[NAME_FIELD] = fields['nome'] if fields['nome'].present?
    out[PHONE_FIELD] = fields['whatsapp'] if fields['whatsapp'].present?
    out[EMAIL_FIELD] = fields['email'] if fields['email'].present?
    (required_fields(fields) & ANSWER_FIELDS).each do |key|
      value = answer_value(key, fields[key])
      out[QUESTIONS[key]['campo']] = value if value
    end
    out
  end

  # Campos a mais no POST do lead ao n8n (SocialSelling::LeadHandoff#lead_payload) quando a conversa veio do comentário.
  def lead_extras(conversation, fields)
    st = state(conversation)
    return {} if st['started_at'].blank?

    fields = canonical(fields)
    marca = answer_value('marca', fields['marca'])
    segmento = marca == 'Tenho uma marca de semijoias' ? 'Semijoias' : answer_value('outro_segmento', fields['outro_segmento'])
    { segmento: segmento, origem: ORIGIN, form_id: FORM_ID, form_name: FORM_NAME, respostas: answers(fields),
      comentario: { texto: st['comment_text'], publicacao_id: st['media_id'], anuncio_id: st['ad_id'],
                    comentario_id: st['comment_id'], gatilho: st['source'], story_url: st['story_url'] }.compact }
  end

  def origin_line(conversation, username)
    if state(conversation)['source'] == 'story'
      return "Origem: Resposta \"#{state(conversation)['comment_text'].to_s.first(60)}\" a um Story/anúncio no Instagram" \
             "#{" (@#{username})" if username}"
    end

    "Origem: Comentário \"#{state(conversation)['comment_text'].to_s.first(60)}\" no Instagram#{" (@#{username})" if username}"
  end

  # ---------- lembrete único ----------
  # Chamado depois de cada resposta do agente (AgentBots::PacedReplyJob) e da criação de cada mensagem de saída do bot.
  def after_bot_reply(conversation)
    return unless active?(conversation)
    return if state(conversation)['reminded_at'].present?

    last_out = conversation.messages.where(message_type: :outgoing, private: false).reorder(created_at: :desc).first
    return unless last_out

    hours = SocialSellingSetting.find_by(inbox_id: conversation.inbox_id)&.[](:diagnostic_reminder_hours).to_f
    hours = 2 unless hours.positive?
    SocialSelling::DiagnosticReminderJob.set(wait: hours.hours).perform_later(conversation.id, last_out.id)
  rescue StandardError => e
    Rails.logger.warn("[Diagnostic] after_bot_reply falhou #{e.class.name}")
  end

  # Um lembrete só, dentro da janela de 24 h (contada da última mensagem da pessoa), se ela parou de responder depois
  # da nossa mensagem `after_message_id`, não terminou (lead não guardado/enviado) e a IA segue ligada.
  def remind!(conversation, after_message_id, now: Time.current)
    conversation.with_lock do
      st = state(conversation)
      next :inativo if st['started_at'].blank?
      next :ja_lembrado if st['reminded_at'].present?
      next :lead if SocialSelling::LeadHandoff.state(conversation)['status'].present?
      next :ia_desligada if conversation.label_list.include?('ia-desativada')

      anchor = conversation.messages.find_by(id: after_message_id)
      next :sem_ancora unless anchor

      newer = conversation.messages.where(private: false).where('created_at > ?', anchor.created_at)
      next :respondeu if newer.where(message_type: :incoming).exists?
      next :nova_saida if newer.where(message_type: :outgoing).exists? # outro lembrete agendado cuida

      last_in = conversation.messages.where(message_type: :incoming).reorder(created_at: :desc).pick(:created_at)
      next :fora_da_janela if last_in.nil? || last_in < now - 23.hours

      text = SocialSellingSetting.find_by(inbox_id: conversation.inbox_id)&.[](:diagnostic_reminder_text).presence ||
             SocialSellingSetting::DEFAULTS['diagnostic_reminder_text']
      write!(conversation, st.merge('reminded_at' => now.iso8601))
      conversation.messages.create!(inbox_id: conversation.inbox_id, message_type: :outgoing, content: SocialSelling::PlainText.clean(text),
                                    content_attributes: { 'social_diagnostico_lembrete' => true })
      :enviado
    end
  end
end
