# Triagem do perfil ANTES da primeira mensagem (porta do perfil_triagem.py, 09/12/2026).
# Dados: Graph API (business_discovery) e/ou a descrição manual do perfil feita na tela (profile_notes).
# Decisão: 1 chamada de modelo com saída estruturada; depois as regras fixas de SocialSelling::Decision.
class SocialSelling::Triage
  CLASSES = %w[vende_com_revendedoras vende_sem_revenda nao_vende inconclusivo].freeze
  SINAIS_REVENDA = %w[revendedora revendedor consultora consignado consignação consignacao cadastre-se representante
                      atacado catálogo catalogo maleta mostruário mostruario].freeze

  SCHEMA = {
    type: 'object', additionalProperties: false,
    required: %w[classe segmento sinais gancho confianca estagio_visual grid foto_perfil abordagem decisao motivo_decisao genero],
    properties: {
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
    Classes: vende_com_revendedoras (sinais de rede de revenda/consignado/cadastro de revendedoras); vende_sem_revenda
    (marca/loja que vende, sem sinal de revenda); nao_vende (cliente final, criador de conteúdo sem produto, perfil sem
    negócio); inconclusivo (perfil pessoal ou dados insuficientes para saber).
    DECISÃO (decisao): a Incon aborda quem pode ser dono(a) de marca ou ter condição de começar/contratar.
    nao_abordar: quem trabalha com marketing, agência, tráfego pago, social media, consultoria, assessoria ou mentoria
    para empresas (par ou concorrente, classe nao_vende); criança/adolescente; perfil sem cuidado (fotos amadoras ou aleatórias,
    selfies soltas) e sem nenhum sinal de negócio ou renda (panfleto genérico de terceiros, conta abandonada, só memes); perfil de outro país sem relação com o Brasil.
    abordar: marca/negócio real (mesmo com perfil fechado ou bio curta); e PERFIL PESSOAL de adulto com sinais de
    seriedade/renda (profissão qualificada como engenharia, saúde, direito, agro; formação; fotos cuidadas de família ou
    viagem; bio bem escrita), mesmo sem marca visível: muita dona de marca de semijoias usa o perfil pessoal, e quem
    acabou de seguir a Incon tem interesse no tema. Nesse caso classe inconclusivo e a abordagem é a pergunta direta
    sobre revendedoras. Dúvida sem nenhum desses sinais = nao_abordar.
    Imagens: avalie composição, fotografia, design e consistência (grid bem montado = cuidado com a marca, elogie com fato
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
    profile = simulation ? { 'erro' => 'simulacao' } : @fetcher.fetch(prospect.username)
    fonte = if simulation then notes.present? ? 'simulacao' : 'sem_dados'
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
    images = profile['erro'] ? [] : @fetcher.images(profile)
    content = [{ type: 'text', text: text + (images.any? ? "\n(1ª imagem = foto de perfil; demais = grid, do mais recente)" : '') }] +
              images.map { |url| { type: 'image_url', image_url: { url: url, detail: 'low' } } }
    result = SocialSelling::Llm.new(@setting).chat([{ role: 'system', content: PROMPT }, { role: 'user', content: content }],
                                                   schema: SCHEMA, name: 'triagem')
    base.merge(result).merge('sinais_texto' => SINAIS_REVENDA.select { |s| text.downcase.include?(s) })
  end

  private

  def base_dossier(profile, fonte)
    {
      'fonte' => fonte, 'erro_graph' => profile['erro'], 'bio' => profile['biography'].to_s.first(300),
      'nome_perfil' => profile['name'], 'seguidores' => profile['followers_count'],
      'site' => profile['website'], 'profile_picture_url' => profile['profile_picture_url'],
      'triado_em' => Time.current.iso8601
    }.compact
  end

  def profile_text(profile, notes)
    lines = []
    unless profile['erro']
      captions = Array(profile.dig('media', 'data')).map { |m| m['caption'].to_s.tr("\n", ' ').first(400) }.compact_blank
      lines += ["nome: #{profile['name']}", "bio: #{profile['biography']}", "site: #{profile['website']}",
                "seguidores: #{profile['followers_count']}", 'legendas recentes:'] + captions.map { |c| "- #{c}" }
    end
    lines << "Descrição do perfil feita pela equipe (fonte confiável, o que se vê no perfil): #{notes}" if notes.present?
    lines.join("\n")
  end
end
