# Regras fixas depois da triagem (porta de ciclo.decidir, 09/12/2026). Retorna [abordar?, motivo].
module SocialSelling::Decision
  PEER = /marketing|ag[eê]ncia|tr[aá]fego|assessoria|consultoria|mentoria|infoprodut|social media|copywrit/i
  # Marcas de venda direta por catálogo: quem as divulga revende marca de terceiros, não é dono(a) de marca
  # (Ricardo, 11/12/2026, caso @rogeriodiniz999).
  THIRD_PARTY_CATALOG = Regexp.union(
    /(?<![\p{L}\d])(?:natura|avon|botic[aá]rio|eudora|jequiti|hinode|mary ?kay|abelha rainha|quatro esta[cç](?:[oõ]es|ao|ão))(?![\p{L}\d])/i,
    /(?<![\p{L}\d])(?:odorata|tupperware|demillus|racco|herbalife)(?![\p{L}\d])/i,
    /imp[eé]rio dos cat[aá]logos/i
  )

  def self.call(dossier, force: false)
    return [true, 'aprovado manualmente'] if force
    return [false, dossier['motivo_decisao'].presence || 'sem dados do perfil'] if dossier['fonte'] == 'sem_dados'
    return [false, "não vende: #{dossier['motivo_decisao']}"] if dossier['classe'] == 'nao_vende'

    # nome e categoria do perfil entram na checagem: perfil pessoal/privado lido pelo navegador pode ter bio vazia
    text = [dossier['motivo_decisao'], dossier['gancho'], dossier['bio'], dossier['nome_perfil'], dossier['categoria'],
            *Array(dossier['sinais'])].join(' ')
    return [false, 'marketing/agência/consultoria: par ou concorrente da Incon'] if text.match?(PEER) && dossier['classe'] != 'vende_com_revendedoras'
    return [false, "revende marca de terceiros (catálogo): #{dossier['motivo_decisao']}"] if dossier['revende_marca_de_terceiros'] == true
    return [false, 'revende catálogo de marca de terceiros (venda direta), não é dono(a) de marca'] if text.match?(THIRD_PARTY_CATALOG)
    return [false, dossier['motivo_decisao'].presence || 'fora do perfil'] unless dossier['decisao'] == 'abordar'

    [true, dossier['motivo_decisao'].presence || 'abordar']
  end
end
