# Primeira mensagem de Direct do Social Selling.
#
# Regras de 10/12/2026 (Ricardo, depois da 1ª abertura real "Oi, La! / Aqui é da Incon. / Hoje você trabalha com
# revendedoras?", seca e com nome errado): a mensagem mostra que alguém da Incon OLHOU o perfil e entendeu o negócio.
# - Observação concreta obrigatória (fato real do perfil; nada de elogio vago nem vida pessoal).
# - Pergunta adaptada à classe da triagem: quem já recruta revendedoras não é perguntado se trabalha com revendedoras;
#   revendedora/representante é tratada pela posição dela (equipe, captação), não como dona da marca.
# - Saudação: nome só de pessoa; marca/loja (ou nome que é pedaço do nome da loja, como "La" de "L&A") = "Oi, tudo bem?".
# - Se já houver mensagens na conversa (a pessoa escreveu para a conta), o modelo lê o histórico antes de escrever.
# - Sem modelo ou texto recusado duas vezes: devolve nil e NADA é enviado (o prospect fica na fila).
# Regras de 11/12/2026 (Ricardo, depois da abertura a @jessicadorsmenezes que descrevia bio, foto e "ambiente de loja
# com aparência bem cuidada"): soava stalker. A mensagem nasce da curiosidade pelo NEGÓCIO; elogio só natural e leve;
# nunca descrever foto/aparência/bio/grid nem dizer onde viu. VERSION 3 refaz as aberturas antigas antes do envio.
# O modelo devolve JSON (tipo_perfil, nome_pessoa, observacao, mensagem); o validador confere as regras no texto.
class SocialSelling::OpeningWriter
  VERSION = 3 # dossier['abertura_versao']: aberturas geradas por regras antigas são refeitas antes do envio
  MANUAL = 'manual'.freeze
  HISTORY_LIMIT = 20

  TIPOS = %w[marca_loja revendedora_representante pessoal_com_marca pessoal].freeze
  SCHEMA = {
    type: 'object', additionalProperties: false,
    required: %w[tipo_perfil nome_pessoa observacao mensagem],
    properties: {
      tipo_perfil: { type: 'string', enum: TIPOS },
      nome_pessoa: { type: 'string', description: 'Primeiro nome de PESSOA usado na saudação; vazio se for marca/loja ou se não houver certeza.' },
      observacao: { type: 'string', description: 'O assunto do comentário: a marca ou o negócio, dito com naturalidade.' },
      mensagem: { type: 'string', description: 'O texto final da mensagem, com parágrafos separados por \\n\\n.' }
    }
  }.freeze

  PROMPT = <<~TXT.squish.freeze
    Você escreve a PRIMEIRA mensagem de Direct do Instagram @incon.vendas. A Incon é uma assessoria para marcas que vendem
    com revendedoras em consignação (semijoias, bijuteria, moda, lingerie, cosméticos). Português do Brasil, do jeito que
    uma pessoa escreve no Direct: leve, simpático, curto, sem cara de robô nem de vendedor.
    O ESPÍRITO: curiosidade genuína pelo negócio da pessoa. No Brasil, interesse sincero pelo negócio do outro é muito bem
    recebido. A mensagem tem que parecer de alguém que conhece o mercado e ficou curioso, NUNCA de alguém que investigou o
    perfil. Nada de "stalker": não descreva o que viu nem onde viu.
    PROIBIDO (soa como vigilância): falar da foto, da aparência, do ambiente, da roupa, do rosto; dizer "vi na bio", "a bio
    cita", "seu perfil mostra", "no seu grid/feed/posts/stories", "olhei seu perfil"; listar características do perfil;
    elogiar a pessoa fisicamente; vida pessoal, família, filhos, estado civil, religião; comentar perfil privado ou com
    pouca informação; inventar o que não está no material.
    ANTES DE ESCREVER, entenda com quem está falando (nome do perfil, bio, categoria, sinais, grid e foto servem só para
    VOCÊ entender o negócio; não são assunto da mensagem).
    tipo_perfil: marca_loja (o perfil é de uma loja/marca/empresa), revendedora_representante (revende ou representa a
    marca de outra empresa: consultora, revendedora, distribuidora), pessoal_com_marca (perfil de pessoa que tem a própria
    marca, ex. "CEO @marca"), pessoal (perfil pessoal sem marca visível).
    SAUDAÇÃO (1º parágrafo): marca_loja = "Oi, tudo bem?" (NUNCA invente nome a partir do nome da loja); pessoa com
    primeiro nome confiável = "Oi, <Nome>, tudo bem?" ou "Oi, <Nome>!"; na dúvida, "Oi, tudo bem?". nome_pessoa = o nome
    usado na saudação, ou vazio.
    SÓ se a origem for novo_seguidor, dê boas-vindas porque a pessoa acabou de seguir a Incon ("Que bom ter você por
    aqui!"; ou "Seja muito bem-vinda!" se feminino, bem-vindo se masculino), num parágrafo próprio depois da saudação.
    Para qualquer outra origem (seguidor_existente etc.), NADA de boas-vindas.
    COMENTÁRIO (2º parágrafo, obrigatório): uma frase curta e natural sobre o NEGÓCIO, como se puxa assunto com alguém do
    ramo: um elogio leve à marca ou ao que ela vende, ou a curiosidade que você teve. Cite a marca pelo nome quando houver.
    Bons exemplos: "Que legal a Maria Flor Semijoias!"; "Adoro ver marca de semijoias crescendo, fiquei curioso pra saber
    como vocês vendem."; "Semijoia é um mercado que eu acompanho muito!"; "Lingerie é um mercado que eu gosto muito, e me bateu uma curiosidade."; "Que bacana que vocês
    trabalham com consignação!". Ruins (não escreva assim): "Vi que a bio cita a Maria Flor e a foto mostra um ambiente de
    loja bem cuidado."; "Vi na bio que você empreende com semijoias."; "Notei que seu grid tem fotos de produtos.".
    SEM MARCA VISÍVEL (perfil pessoal, inconclusivo): não force elogio nem invente; puxe assunto pelo segmento, se houver
    ("Semijoia é um mercado que eu acompanho muito!"), ou diga com simplicidade por que chamou ("Estou conversando com
    algumas pessoas que empreendem por aqui e fiquei curioso sobre o seu trabalho."). Nunca frases vagas sobre o jeito da
    pessoa ("quem empreende de um jeito mais pessoal").
    VARIE: não comece sempre com "Que legal"; alterne aberturas naturais ("Que bacana", "Adoro", "Gosto muito de",
    "Achei bacana", uma curiosidade direta). Use o nome da marca como as pessoas falam (sem sufixos estranhos do nome de
    perfil, como "Am", "Oficial", "Store" ou números).
    PERGUNTA (último parágrafo, a ÚNICA pergunta além de "tudo bem?"): uma pergunta simples e curiosa sobre COMO o negócio
    vende, adaptada à classe da triagem:
    vende_sem_revenda ou inconclusivo = "Hoje vocês vendem mais direto ou também trabalham com revendedoras?", "Vocês já
    trabalham com revendedoras?" ou "Hoje a venda é mais pela loja ou também por revendedoras?" (alternativa permitida);
    vende_com_revendedoras = ela JÁ trabalha com revendedoras: NÃO pergunte isso; pergunte com curiosidade sobre a
    operação, ex. "Como está a entrada de revendedora nova aí?" ou "Hoje vocês têm quantas revendedoras mais ou menos?";
    revendedora_representante = é lead também; pergunte coerente com a posição dela (a equipe dela, como ela traz gente
    nova para a equipe), sem tratá-la como dona da marca; pessoal_com_marca = pergunte sobre a marca dela.
    Use "você" para pessoa e "vocês" para marca/loja. Evite palavras com gênero para quem escreve (não diga "fiquei
    curiosa"; "fiquei curioso" ou "me bateu uma curiosidade" servem).
    Se houver HISTÓRICO de conversa, leia-o antes: não repita o que já foi dito, responda ao que a pessoa escreveu e
    trate-a de forma coerente com a conversa.
    Formato: EXATAMENTE 3 parágrafos curtos separados por linha em branco (\\n\\n): saudação; o comentário (no máximo
    uns 18 palavras, uma ideia só); a pergunta. Só novo_seguidor tem 4 (saudação, boas-vindas, comentário, pergunta).
    Nunca escreva @ de nenhum perfil. Sem preço, reunião, horário, áudio, lista ou link; no máximo 1 emoji; nunca as
    palavras gancho, dossiê ou triagem.
  TXT

  GREETING_NAME = /\AOi,\s+(?!tudo\b)([\p{L}'-]+)/i
  WELCOME_ONLY = /\A(Vi que voc[eê] chegou por aqui|Que bom ter voc[eê]|Seja (muito )?bem-vind)[^.!?]*[.!?]\z/i
  THEME = /revend|revenda|consultor|representant|equipe|pedido|cadastr|capta|gente nova|entrada de|distribu|venda|vend[ea]m?\b/i
  ALREADY_ANSWERED = /(trabalha|conta)\w*\s+(j[aá]\s+|tamb[eé]m\s+)*com\s+revend/i

  def initialize(setting)
    @setting = setting
  end

  # Texto validado ou nil (sem modelo/recusado): quem chama não envia nada com nil.
  def call(prospect)
    @last_result = nil
    dossier = prospect.dossier || {}
    ficha = dossier.slice('classe', 'segmento', 'sinais', 'gancho', 'motivo_decisao', 'grid', 'foto_perfil', 'abordagem',
                          'genero', 'bio', 'categoria', 'nome_perfil', 'site')
    history = self.class.history_text(prospect)
    feedback = ''
    2.times do
      data = SocialSelling::Llm.new(@setting).chat(
        [{ role: 'system', content: PROMPT },
         { role: 'user', content: "Origem: #{self.class.welcome?(prospect) ? 'novo_seguidor' : prospect.origin}\n" \
                                  "Conta: @#{prospect.username}\nNome exibido: #{prospect.display_name.presence || '(vazio)'}\n" \
                                  "Primeiro nome candidato: #{self.class.person_name(prospect) || '(nenhum confiável)'}\n" \
                                  "Perfil (triagem): #{ficha.to_json}\n" \
                                  "Histórico da conversa: #{history.presence || '(nenhuma mensagem)'}#{feedback}" }],
        schema: SCHEMA, name: 'abertura'
      )
      text = clean(data['mensagem'])
      reason = self.class.invalid_reason(text, classe: dossier['classe'], tipo: data['tipo_perfil'],
                                               name: self.class.person_name(prospect), observacao: data['observacao'],
                                               welcome: self.class.welcome?(prospect))
      unless reason
        @last_result = data.merge('mensagem' => text)
        return text
      end

      feedback = "\nA versão anterior foi recusada (#{reason}): #{text.to_s.first(400).inspect}. Reescreva cumprindo as regras."
    end
    nil
  rescue SocialSelling::Llm::Error
    nil
  end

  attr_reader :last_result

  # Gera e grava no prospect (com a versão das regras). Devolve o texto ou nil.
  def assign(prospect)
    text = call(prospect)
    text = SocialSelling::PlainText.clean(text) if text
    prospect.opening_message = text
    prospect.dossier = (prospect.dossier || {}).merge('abertura_versao' => VERSION) if text
    text
  end

  # A abertura gravada foi feita pelas regras atuais (ou escrita à mão na tela)?
  def self.current?(prospect)
    return false if prospect.opening_message.blank?

    [VERSION, MANUAL].include?((prospect.dossier || {})['abertura_versao']) || edited_by_hand?(prospect)
  end

  def self.edited_by_hand?(prospect)
    Array(prospect.events).any? { |e| e['type'] == 'editado' && e['text'].to_s.include?('opening_message') }
  end

  # Teste = simulação de novo seguidor: mesmas boas-vindas.
  def self.welcome?(prospect)
    %w[novo_seguidor teste].include?(prospect.origin)
  end

  # Primeiro nome só quando é de pessoa: o 1º termo do nome exibido tem que ser uma palavra inteira, sem símbolos
  # (L&A, Loja, Ateliê...), com 3+ letras, e não pode ser o próprio nome de marca do username.
  STORE_WORDS = /\A(loja|ateli[eê]|atelier|boutique|store|shop|moda|modas|semijoias|semi|joias|bijus?|bijuterias?|cosm[eé]ticos?|
                  lingerie|acess[oó]rios|variedades|cia|casa|espa[cç]o|studio|est[uú]dio|grupo|empresa|marca|oficial|
                  the|by|sua|seu|meu|minha|revenda|consultora|distribuidora|atacado|incon|cristo|jesus|deus|dr|dra|
                  pastora?|pr|profa?|eu|sou)\z/ix
  def self.person_name(prospect)
    raw = prospect.display_name.to_s.strip.split(/\s+/).first.to_s
    return nil unless raw.match?(/\A\p{L}[\p{L}'-]*\z/)
    return nil if raw.length < 3 || raw.match?(STORE_WORDS)

    raw.capitalize
  end

  # nil = válida; senão o motivo. Sem os parâmetros (edição na tela), só as regras de conteúdo e formato.
  WELCOME = /bem-vind|chegou por aqui|que bom ter voc/i
  # descrever o perfil soa vigilância (pedido de Ricardo em 11/12/2026); elogio à marca ("que linda a marca") é permitido
  STALKER = /\bfotos?\b|apar[eê]ncia|\bambiente\b|\bbio\b|\bgrid\b|\bfeed\b|\bposts?\b|postage|stories|destaques|
             (seu|sua|teu|tua|no|o)\s+perfil|perfil\s+(mostra|cita|traz)|bem\s+cuidad|\bnotei\b|reparei|olhei|fu[cç]ei|
             \bcita\b|\bmenciona|\bsorri|\brosto\b/ix
  # vida pessoal/família/religião e detalhes de privacidade nunca entram na mensagem (pedido de Ricardo)
  PERSONAL = /casad|marido|espos[ao]|\bfilh[oa]s?\b|fam[ií]lia|namorad|gr[aá]vid|\bm[aã]e\b|b[ií]blia|igreja|\bdeus\b|religi|
              perfil\s+(est[aá]\s+)?(privado|fechado)/ix

  def self.invalid_reason(text, classe: nil, tipo: nil, name: :any, observacao: :any, welcome: nil)
    t = text.to_s.strip
    paras = t.split(/\n{2,}/).map(&:strip).reject(&:empty?)
    last = paras.last.to_s
    questions = t.gsub(/tudo bem\s*\?/i, '').count('?')
    return 'tamanho' if t.empty? || t.length > 420
    return 'conteudo_proibido' if t.match?(/r\$|\d{3,}|reuni|agend|hor[aá]rio|[aá]udio|desconto|promo|http|www\./i)
    return 'vazamento_interno' if t.match?(/gancho|dossi|triagem/i)
    return 'sem_paragrafos' if paras.size < 2
    return 'uma_pergunta_no_fim' if questions != 1 || !t.end_with?('?')
    return 'pergunta_fora_do_tema' unless last.match?(THEME)
    return 'paragrafos' if paras.size > 4
    return 'emoji' if t.scan(/\p{Extended_Pictographic}/).size > 1
    return 'descreve_o_perfil' if t.match?(STALKER)
    return nil if name == :any # edição manual: sem a checagem de saudação/observação

    return 'tamanho' if t.length > (welcome ? 360 : 300)
    return 'arroba' if t.include?('@')
    return 'vida_pessoal' if t.match?(PERSONAL)
    return 'boas_vindas_indevida' if !welcome && t.match?(WELCOME)
    return 'paragrafos' if paras.size > (welcome ? 4 : 3)

    return 'saudacao' unless paras.first.match?(/\AOi\b/i)

    greeted = paras.first[GREETING_NAME, 1]
    return 'nome_invalido' if greeted && (name.nil? || tipo == 'marca_loja' || greeted.casecmp(name.to_s) != 0)
    return 'sem_paragrafos' if paras.size < 3

    middle = paras[1..-2].reject { |p| p.match?(WELCOME_ONLY) }
    return 'sem_observacao' if middle.empty? || middle.join(' ').split.size < 3 || observacao.to_s.split.size < 2
    return 'pergunta_ja_respondida' if classe == 'vende_com_revendedoras' && last.match?(ALREADY_ANSWERED)

    nil
  end

  # Últimas mensagens da conversa (Evo + importadas do Direct), da mais antiga para a mais nova.
  def self.history_text(prospect, limit: HISTORY_LIMIT)
    conv = prospect.conversation
    return '' unless conv

    msgs = conv.messages.where(message_type: %i[incoming outgoing], private: false)
               .where.not(content: [nil, '']).reorder(created_at: :desc).limit(limit).to_a.reverse
    msgs.map do |m|
      who = m.incoming? ? 'Pessoa' : 'Incon'
      "[#{m.created_at.in_time_zone('America/Sao_Paulo').strftime('%d/%m %H:%M')}] #{who}: #{m.content.to_s.squish.first(400)}"
    end.join("\n")
  end

  private

  def clean(text)
    t = text.to_s.strip.delete_prefix('"').delete_suffix('"').gsub('\\n', "\n").delete("\r")
    t = t.gsub(/(?<=[.!?])[ \t]*\n(?!\n)/, "\n\n").gsub(/\n{3,}/, "\n\n")
    t.gsub(/(?<=[.!?])[ \t]+(?=[A-ZÁÉÍÓÚÂÊÔÃÕÇ])/, "\n\n") # frase colada na outra vira parágrafo
  end
end
