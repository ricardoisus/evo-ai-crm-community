# Texto humano nas mensagens do agente do Instagram (Ricardo, 11/12/2026): a Incon não usa travessão (— ou –).
# O prompt já proíbe, mas o modelo escapa; este filtro é a garantia, aplicada no último passo antes de a mensagem sair.
#   "tem tudo a ver — vocês já trabalham?"  ->  "tem tudo a ver, vocês já trabalham?"
#   "Retomando por aqui—a Incon ajuda"      ->  "Retomando por aqui, a Incon ajuda"
# Intervalos numéricos ("10–20") viram hífen. Hífen comum não muda.
module SocialSelling::PlainText
  DASH = /[—–]/
  SPACED = /[ \t]*#{DASH}[ \t]*/
  RANGE = /(?<=\d)#{DASH}(?=\d)/

  module_function

  def dashes?(text)
    text.to_s.match?(DASH)
  end

  def clean(text)
    return text unless dashes?(text)

    text.to_s.gsub(RANGE, '-').gsub(/[ \t]*#{DASH}[ \t]*(?=\n|\z)/, '').gsub(SPACED, ', ').gsub(/,\s*,/, ',')
  end

  # Só a caixa do Social Selling (Incon no Instagram): os outros clientes do CRM não mudam.
  def applies?(inbox)
    inbox.present? && SocialSellingSetting.exists?(inbox_id: inbox.id)
  end
end
