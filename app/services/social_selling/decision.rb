# Regras fixas depois da triagem (porta de ciclo.decidir, 09/12/2026). Retorna [abordar?, motivo].
module SocialSelling::Decision
  PEER = /marketing|ag[eê]ncia|tr[aá]fego|assessoria|consultoria|mentoria|infoprodut|social media|copywrit/i

  def self.call(dossier, force: false)
    return [true, 'aprovado manualmente'] if force
    return [false, dossier['motivo_decisao'].presence || 'sem dados do perfil'] if dossier['fonte'] == 'sem_dados'
    return [false, "não vende: #{dossier['motivo_decisao']}"] if dossier['classe'] == 'nao_vende'

    # nome e categoria do perfil entram na checagem: perfil pessoal/privado lido pelo navegador pode ter bio vazia
    text = [dossier['motivo_decisao'], dossier['gancho'], dossier['bio'], dossier['nome_perfil'], dossier['categoria'],
            *Array(dossier['sinais'])].join(' ')
    return [false, 'marketing/agência/consultoria: par ou concorrente da Incon'] if text.match?(PEER) && dossier['classe'] != 'vende_com_revendedoras'
    return [false, dossier['motivo_decisao'].presence || 'fora do perfil'] unless dossier['decisao'] == 'abordar'

    [true, dossier['motivo_decisao'].presence || 'abordar']
  end
end
