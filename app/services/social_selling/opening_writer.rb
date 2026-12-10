# Primeira mensagem de Direct (porta de ciclo.gerar_abertura, com as regras aprovadas por Ricardo em 09/12/2026):
# cada frase em um parágrafo, UMA pergunta no fim, curta e sem alternativa, sempre sobre revendedoras.
# Novo seguidor: boas-vindas (o padrão de Ricardo com melhor taxa de resposta). Sem modelo disponível: texto padrão.
class SocialSelling::OpeningWriter
  QUESTION = 'Hoje você trabalha com revendedoras?'.freeze

  PROMPT = <<~TXT.squish.freeze
    Você escreve a PRIMEIRA mensagem de Direct do Instagram @incon.vendas (Incon: assessoria para marcas que vendem com
    revendedoras em consignação). Português do Brasil, tom próximo, como uma pessoa da equipe escreveria.
    Formato obrigatório: 2 a 4 frases curtas, CADA uma em seu próprio parágrafo (separe com uma linha em branco: \\n\\n).
    1ª linha: "Oi, <primeiro nome>!" (ou só "Oi!" sem nome). Se a origem for novo_seguidor, a 2ª frase dá as boas-vindas
    porque a pessoa começou a seguir a Incon: "Vi que você chegou por aqui, seja muito bem-vinda!" (bem-vindo se o gênero
    for masculino; se indefinido, use "Vi que você chegou por aqui, que bom ter você com a gente!"). Opcional: UMA frase
    com um fato concreto do perfil (bio, marca, o que o grid mostra), só se houver fato real; nunca elogio vago, nunca
    sobre a vida pessoal/família da pessoa, nunca as palavras gancho, dossiê ou triagem. Última frase, sempre:
    "Hoje você trabalha com revendedoras?" (ou "Hoje você também trabalha com revendedoras?"). Sem preço, reunião,
    horário, áudio, lista ou link; no máximo 1 emoji. Responda SOMENTE com o texto da mensagem.
  TXT

  def initialize(setting)
    @setting = setting
  end

  def call(prospect)
    dossier = prospect.dossier || {}
    ficha = dossier.slice('classe', 'segmento', 'gancho', 'grid', 'foto_perfil', 'abordagem', 'genero', 'bio')
    feedback = ''
    2.times do
      text = clean(SocialSelling::Llm.new(@setting).chat(
                     [{ role: 'system', content: PROMPT },
                      { role: 'user', content: "Origem: #{self.class.welcome?(prospect) ? 'novo_seguidor' : prospect.origin}\nPrimeiro nome: #{prospect.first_name || '(desconhecido)'}\n" \
                                               "Perfil: #{ficha.to_json}#{feedback}" }]
                   ))
      reason = self.class.invalid_reason(text)
      return text unless reason

      feedback = "\nA versão anterior foi recusada (#{reason}). Reescreva cumprindo as regras."
    end
    self.class.default_text(prospect)
  rescue SocialSelling::Llm::Error
    self.class.default_text(prospect)
  end

  def self.default_text(prospect)
    name = prospect.first_name
    greeting = name ? "Oi, #{name}!" : 'Oi!'
    welcome = welcome?(prospect) ? 'Vi que você chegou por aqui, que bom ter você com a gente!' : 'Aqui é da Incon.'
    "#{greeting}\n\n#{welcome}\n\n#{QUESTION}"
  end

  # Teste = simulação de novo seguidor: mesmas boas-vindas.
  def self.welcome?(prospect)
    %w[novo_seguidor teste].include?(prospect.origin)
  end

  # nil = válida; senão o motivo (mesmas regras do validador do ciclo, ajustadas às boas-vindas).
  def self.invalid_reason(text)
    t = text.to_s.strip
    last = t.split("\n").last.to_s
    return 'tamanho' if t.empty? || t.length > 380
    return 'conteudo_proibido' if t.match?(/r\$|\d{3,}|reuni|agend|hor[aá]rio|[aá]udio|desconto|promo|http/i)
    return 'vazamento_interno' if t.match?(/gancho|dossi|triagem/i)
    return 'alternativa' if last.match?(/\bou\b/i)
    return 'pergunta_fora_do_tema' unless last.match?(/revendedora/i)
    return 'uma_pergunta_no_fim' if t.count('?') != 1 || !t.end_with?('?')
    return 'sem_paragrafos' unless t.include?("\n\n")
    return 'frases' if t.scan(/[.!?](\s|\z)/).size > 4

    nil
  end

  private

  def clean(text)
    t = text.to_s.strip.delete_prefix('"').delete_suffix('"').gsub('\\n', "\n").delete("\r")
    t = t.gsub(/(?<=[.!?])[ \t]*\n(?!\n)/, "\n\n").gsub(/\n{3,}/, "\n\n")
    t.gsub(/(?<=[.!])[ \t]+(?=[A-ZÁÉÍÓÚÂÊÔÃÕÇ])/, "\n\n") # frase colada na outra vira parágrafo
  end
end
