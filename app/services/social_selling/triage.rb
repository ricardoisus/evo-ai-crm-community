# Triagem do perfil ANTES da primeira mensagem (porta do perfil_triagem.py, 09/12/2026).
# Dados: Graph API (business_discovery) primeiro; se ela recusar (perfil pessoal/privado), o perfil lido pelo navegador
# do homelab (instagram-gateway, no máximo 1 leitura por minuto por caixa); e/ou a descrição manual feita na tela.
# Sem vez no navegador (vaga do minuto ocupada, homelab fora, sessão bloqueada) -> Deferred: o perfil continua
# pendente_triagem e tenta de novo depois, em vez de virar "sem dados" e ir para Perdido.
# Decisão: 1 chamada de modelo com saída estruturada; depois as regras fixas de SocialSelling::Decision.
class SocialSelling::Triage
  # A triagem precisa do navegador e ele não pode ser usado agora. graph_error evita repetir a Graph API.
  class Deferred < StandardError
    attr_reader :graph_error

    def initialize(reason, graph_error = nil)
      @graph_error = graph_error
      super(reason)
    end
  end

  GATEWAY_SLOT = 'gateway_profile_until'.freeze
  GATEWAY_EVERY = 60 # segundos entre leituras de perfil pelo navegador
  CLASSES = %w[vende_com_revendedoras vende_sem_revenda nao_vende inconclusivo].freeze
  SINAIS_REVENDA = %w[revendedora revendedor consultora consignado consignação consignacao cadastre-se representante
                      atacado catálogo catalogo maleta mostruário mostruario].freeze

  SCHEMA = {
    type: 'object', additionalProperties: false,
    required: %w[classe segmento sinais gancho confianca estagio_visual grid foto_perfil abordagem decisao motivo_decisao genero
                 revende_marca_de_terceiros],
    properties: {
      revende_marca_de_terceiros: { type: 'boolean',
                                    description: 'true se a pessoa revende ou distribui catálogo/produto de marca de OUTRA empresa ' \
                                                 '(venda direta, consultora, representante), em vez de ter marca própria.' },
      decisao: { type: 'string', enum: %w[abordar nao_abordar] },
      motivo_decisao: { type: 'string', description: '1 frase com o fato visto que sustenta a decisão.' },
      classe: { type: 'string', enum: CLASSES },
      segmento: { type: 'string', enum: %w[semijoias bijuteria moda lingerie cosmeticos outro desconhecido] },
      sinais: { type: 'array', items: { type: 'string' } },
      gancho: { type: 'string', description: 'Fato real e verificável do perfil para citar na abertura; vazio se não houver.' },
      confianca: { type: 'string', enum: %w[alta media baixa] },
      estagio_visual: { type: 'string', enum: %w[estruturada intermediaria iniciando indefinido] },
      grid: { type: 'string', description: '1-2 frases sobre o grid, só o que se vê (ou o que a descrição diz).' },
      foto_perfil: { type: 'string', description: 'O que a foto de perfil mostra.' },
      abordagem: { type: 'string', description: 'Ângulo de abertura (1-2 frases) ancorado em fatos vistos.' },
      genero: { type: 'string', enum: %w[feminino masculino indefinido], description: 'Pelo nome/foto; dúvida = indefinido.' }
    }
  }.freeze

  PROMPT = <<~TXT.squish.freeze
    Você faz a triagem de um perfil do Instagram para a Incon, assessoria para marcas que vendem com revendedoras em
    consignação (semijoias, bijuteria, moda, lingerie, cosméticos). Use SOMENTE o que for fornecido (texto do perfil,
    descrição feita por uma pessoa da equipe e imagens). Nunca invente; 'gancho' deve estar literalmente no material.
    Classes: vende_com_revendedoras (marca PRÓPRIA com sinais de rede de revenda/consignado/cadastro de revendedoras); vende_sem_revenda
    (marca/loja que vende, sem sinal de revenda); nao_vende (cliente final, criador de conteúdo sem produto, perfil sem
    negócio); inconclusivo (perfil pessoal ou dados insuficientes para saber).
    DECISÃO (decisao): a Incon aborda quem pode ser dono(a) de marca ou ter condição de começar/contratar.
    nao_abordar: quem trabalha com marketing, agência, tráfego pago, social media, consultoria, assessoria ou mentoria
    para empresas (par ou concorrente, classe nao_vende); REVENDEDOR(A), CONSULTOR(A) OU DISTRIBUIDOR(A) DE MARCA DE
    TERCEIROS: perfil que divulga catálogos de venda direta de outras empresas (Natura, Avon, Boticário, Eudora, Jequiti,
    Hinode, Mary Kay, Abelha Rainha, Quatro Estações, Odorata, Tupperware, Demillus, Racco e afins), mesmo convidando
    pessoas para 'seja uma consultora/revendedora' dessas marcas: não é dono(a) de marca, e
    revende_marca_de_terceiros=true (Ricardo, 11/12/2026); criança/adolescente; perfil sem cuidado (fotos amadoras ou aleatórias,
    selfies soltas) e sem nenhum sinal de negócio ou renda (panfleto genérico de terceiros, conta abandonada, só memes); perfil de outro país sem relação com o Brasil.
    abordar: marca/negócio real (mesmo com perfil fechado ou bio curta); e PERFIL PESSOAL de adulto com sinais de
    seriedade/renda (profissão qualificada como engenharia, saúde, direito, agro; formação; fotos cuidadas de família ou
    viagem; bio bem escrita), mesmo sem marca visível: muita dona de marca de semijoias usa o perfil pessoal, e quem
    acabou de seguir a Incon tem interesse no tema. Nesse caso classe inconclusivo e a abordagem é a pergunta direta
    sobre revendedoras. Dúvida sem nenhum desses sinais = nao_abordar.
    Imagens: vêm num único mosaico (quadro 1 = foto de perfil, demais = posts em ordem; a legenda do texto diz qual
    quadro é qual). Avalie composição, fotografia, design e consistência (grid bem montado = cuidado com a marca, elogie com fato
    concreto; grid fraco = marca iniciando).
  TXT

  def initialize(setting)
    @setting = setting
    @fetcher = SocialSelling::ProfileFetcher.new(setting)
  end

  # Retorna o dossiê (Hash). Não salva.
  # Origem 'teste' (simulação de novo seguidor): usa SÓ a descrição; o perfil real não é lido.
  def call(prospect)
    notes = prospect.profile_notes.to_s.strip
    simulation = prospect.origin == 'teste'
    profile = simulation ? { 'erro' => 'simulacao' } : read_profile(prospect)
    via_browser = profile.delete('_via') == 'navegador'
    fonte = if simulation then notes.present? ? 'simulacao' : 'sem_dados'
            elsif profile['erro'].nil? && via_browser then notes.present? ? 'navegador+descricao' : 'navegador'
            elsif profile['erro'].nil? then notes.present? ? 'graph+descricao' : 'business_discovery'
            elsif notes.present? then 'descricao_manual'
            else
              'sem_dados'
            end
    base = base_dossier(profile, fonte)
    if fonte == 'sem_dados'
      return base.merge('classe' => 'inconclusivo', 'confianca' => 'baixa', 'sinais' => [], 'gancho' => '',
                        'segmento' => 'desconhecido', 'decisao' => 'nao_abordar',
                        'motivo_decisao' => "Sem dados do perfil (#{profile['erro']}). Descreva o perfil ou aprove manualmente.")
    end

    text = profile_text(profile, notes)
    sheet = profile['erro'] ? nil : @fetcher.contact_sheet(profile)
    content = [{ type: 'text', text: text + sheet_legend(sheet) }]
    content << { type: 'image_url', image_url: { url: sheet.data_url, detail: 'high' } } if sheet
    llm = SocialSelling::Llm.new(@setting)
    result = llm.chat([{ role: 'system', content: PROMPT }, { role: 'user', content: content }], schema: SCHEMA, name: 'triagem')
    base.merge(result).merge('sinais_texto' => SINAIS_REVENDA.select { |s| text.downcase.include?(s) })
        .merge('mosaico' => sheet && { 'quadros' => sheet.captions.size, 'bytes' => sheet.bytesize, 'largura' => sheet.width,
                                       'altura' => sheet.height }.compact)
        .merge('tokens' => tokens(llm.last_usage)).compact
  end

  # Consumo da chamada de triagem (medição pedida por Ricardo em 10/12/2026).
  def tokens(usage)
    return unless usage

    {
      'modelo' => @setting[:model].presence || 'gpt-5.4-mini', 'entrada' => usage['prompt_tokens'],
      'saida' => usage['completion_tokens'], 'total' => usage['total_tokens'],
      'entrada_em_cache' => usage.dig('prompt_tokens_details', 'cached_tokens'),
      'raciocinio' => usage.dig('completion_tokens_details', 'reasoning_tokens')
    }.compact
  end

  private

  # business_discovery primeiro; senão o navegador (se configurado). Retorna o perfil ou { 'erro' => ... }.
  def read_profile(prospect)
    pending = prospect.dossier.is_a?(Hash) && prospect.dossier['pendente_navegador']
    graph = pending ? { 'erro' => prospect.dossier['erro_graph'].presence || 'graph_recusou' } : @fetcher.fetch(prospect.username)
    return graph if graph['erro'].nil?

    gateway = SocialSelling::Gateway.new(@setting)
    return graph unless gateway.configured?
    raise Deferred.new('navegador_pausado', graph['erro']) if @setting.browser_paused?
    raise Deferred.new('aguardando_vez_do_navegador', graph['erro']) unless @setting.claim_slot!(GATEWAY_SLOT, GATEWAY_EVERY)

    begin
      gateway.profile(prospect.username).except('read_at').merge('_via' => 'navegador', 'erro' => nil).compact
    rescue SocialSelling::Gateway::NotFound
      { 'erro' => 'perfil_nao_encontrado' }
    rescue SocialSelling::Gateway::Blocked => e
      SocialSelling::Browser.block!(@setting, e.motivo)
      raise Deferred.new("navegador_bloqueado_#{e.motivo}", graph['erro'])
    rescue SocialSelling::Gateway::Error => e
      # homelab fora, ocupado, token errado...: nunca transformar em "sem dados" (iria para Perdido)
      raise Deferred.new("navegador_#{e.code}", graph['erro'])
    end
  end

  def base_dossier(profile, fonte)
    {
      'fonte' => fonte, 'erro_graph' => profile['erro'], 'bio' => profile['biography'].to_s.first(300),
      'privado' => profile['is_private'], 'categoria' => profile['category'],
      'nome_perfil' => profile['name'], 'seguidores' => profile['followers_count'],
      'site' => profile['website'], 'profile_picture_url' => profile['profile_picture_url'],
      'triado_em' => Time.current.iso8601
    }.compact
  end

  # Explica o mosaico ao modelo: quais quadros existem e em que ordem (imagem que não decodificou fica de fora).
  def sheet_legend(sheet)
    return '' unless sheet

    frames = sheet.captions.each_with_index.map { |caption, i| "quadro #{i + 1} = #{caption}" }.join('; ')
    "\nA imagem anexada é UM mosaico com #{sheet.captions.size} quadro(s) numerado(s) no canto, em ordem de leitura " \
      "(da esquerda para a direita, de cima para baixo): #{frames}. Os posts vão do mais recente ao mais antigo; " \
      "'post N' corresponde à legenda 'post N' acima."
  end

  def profile_text(profile, notes)
    lines = []
    unless profile['erro']
      captions = Array(profile.dig('media', 'data')).each_with_index.filter_map do |m, i|
        caption = m['caption'].to_s.tr("\n", ' ').first(400)
        "post #{i + 1}: #{caption}" if caption.present?
      end
      lines += ["nome: #{profile['name']}", "bio: #{profile['biography']}", "site: #{profile['website']}",
                "seguidores: #{profile['followers_count']}"]
      lines << "categoria do perfil: #{profile['category']}" if profile['category'].present?
      lines << 'perfil fechado (privado): o grid não está visível; decida pelo nome, bio e foto' if profile['is_private']
      lines += ['legendas recentes:'] + captions.map { |c| "- #{c}" }
    end
    lines << "Descrição do perfil feita pela equipe (fonte confiável, o que se vê no perfil): #{notes}" if notes.present?
    lines.join("\n")
  end
end
