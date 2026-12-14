# Follow-up do Social Selling (10/12/2026, pedido de Ricardo): cada follow-up é escrito pelo modelo a partir do perfil
# (dossiê da triagem) e do HISTÓRICO da conversa (mensagens da Evo + importadas do Direct), para não repetir a abertura
# nem falar besteira. Os textos de followup_messages da caixa viram só a DIREÇÃO de cada número:
# 1 = retomar com o contexto da Incon; 2 = uma dor comum; 3 = saída graciosa pedindo o WhatsApp.
# Mesmas regras de tom da abertura; sem modelo ou texto recusado duas vezes: nil e nada é enviado.
class SocialSelling::FollowupWriter
  SCHEMA = {
    type: 'object', additionalProperties: false, required: %w[mensagem],
    properties: { mensagem: { type: 'string', description: 'O texto final, com parágrafos separados por \\n\\n.' } }
  }.freeze

  PROMPT = <<~TXT.squish.freeze
    Você escreve um FOLLOW-UP de Direct do Instagram @incon.vendas para uma pessoa que recebeu a primeira mensagem da
    Incon (assessoria para marcas que vendem com revendedoras em consignação) e não respondeu à última mensagem (se ela
    já conversou antes, retome do ponto em que a conversa parou, sem fingir que é o primeiro contato). Português do Brasil,
    tom próximo, simples e respeitoso, como a mesma pessoa da equipe que escreveu antes. LEIA o histórico: não repita
    frases nem a pergunta já feitas, mantenha o mesmo tratamento (nome/"você"/"vocês") e a mesma saudação já usada (sem
    nome se ela foi tratada como marca/loja), e não cumprimente de novo como se fosse a primeira vez. Use o perfil para
    manter o assunto concreto (o que ela vende; se a classe é vende_com_revendedoras ela JÁ trabalha com revendedoras:
    nunca pergunte isso, fale de captação/ativação; se é revendedora/representante de outra marca, fale da equipe dela).
    Nunca descreva o perfil (fotos, bio, posts, "no perfil", "notei", "vi que"): soa vigilância; elogio curto à marca
    pode. Nunca escreva @ de perfis. Siga a DIREÇÃO do número indicada (é guia de conteúdo, não texto para copiar).
    Formato: 2 ou 3 parágrafos curtos separados por linha em branco (\\n\\n); no máximo UMA pergunta, no fim (o
    follow-up 3 pode terminar sem pergunta, pedindo o WhatsApp com DDD); sem preço, reunião, horário, áudio, lista ou
    link; no máximo 1 emoji; nunca as palavras gancho, dossiê ou triagem. Nunca use travessão (o traço longo ou o
    traço médio): escreva com vírgula, ponto ou duas frases curtas.
  TXT

  def initialize(setting)
    @setting = setting
  end

  # history: só para prévia/teste (texto já montado); no ciclo vem sempre da conversa.
  def call(prospect, number, history: nil)
    history ||= SocialSelling::OpeningWriter.history_text(prospect, limit: 30)
    return nil if history.blank? # sem a conversa carregada não há como escrever com contexto

    direction = @setting[:followup_messages][number.to_s].to_s.gsub('{nome}', '')
    ficha = (prospect.dossier || {}).slice('classe', 'segmento', 'sinais', 'gancho', 'motivo_decisao', 'grid', 'genero',
                                           'bio', 'categoria', 'nome_perfil')
    feedback = ''
    2.times do
      data = SocialSelling::Llm.new(@setting).chat(
        [{ role: 'system', content: PROMPT },
         { role: 'user', content: "Follow-up número #{number} de #{@setting[:max_followups]}.\nDireção: #{direction}\n" \
                                  "Conta: @#{prospect.username}\nPerfil (triagem): #{ficha.to_json}\n" \
                                  "Histórico da conversa (mais antiga primeiro):\n#{history}#{feedback}" }],
        schema: SCHEMA, name: 'followup'
      )
      text = clean(data['mensagem'])
      reason = self.class.invalid_reason(text, number: number, history: history, classe: ficha['classe'])
      return text unless reason

      feedback = "\nA versão anterior foi recusada (#{reason}): #{text.to_s.first(400).inspect}. Reescreva cumprindo as regras."
    end
    nil
  rescue SocialSelling::Llm::Error
    nil
  end

  def self.invalid_reason(text, number:, history: '', classe: nil)
    t = text.to_s.strip
    paras = t.split(/\n{2,}/).map(&:strip).reject(&:empty?)
    questions = t.count('?')
    return 'tamanho' if t.empty? || t.length > 480
    return 'conteudo_proibido' if t.match?(/r\$|reuni|agend|hor[aá]rio|[aá]udio|desconto|promo|http|www\./i)
    return 'vazamento_interno' if t.match?(/gancho|dossi|triagem/i)
    return 'sem_paragrafos' if paras.size < 2
    return 'paragrafos' if paras.size > 3
    return 'emoji' if t.scan(/\p{Extended_Pictographic}/).size > 1
    return 'arroba' if t.include?('@')
    return 'descreve_o_perfil' if t.match?(SocialSelling::OpeningWriter::STALKER)
    return 'vida_pessoal' if t.match?(SocialSelling::OpeningWriter::PERSONAL)
    return 'pergunta_ja_respondida' if classe == 'vende_com_revendedoras' && t.match?(SocialSelling::OpeningWriter::ALREADY_ANSWERED)
    return 'uma_pergunta_no_fim' if questions > 1 || (questions == 1 && !t.end_with?('?'))
    return 'sem_pergunta' if questions.zero? && number.to_i < 3
    return 'sem_whatsapp' if number.to_i >= 3 && !t.match?(/whats/i)
    return 'repetiu_mensagem' if paras.any? { |p| p.length > 25 && history.to_s.include?(p) }

    nil
  end

  private

  def clean(text)
    t = text.to_s.strip.delete_prefix('"').delete_suffix('"').gsub('\\n', "\n").delete("\r")
    t = t.gsub(/(?<=[.!?])[ \t]*\n(?!\n)/, "\n\n").gsub(/\n{3,}/, "\n\n")
    SocialSelling::PlainText.clean(t)
  end
end
