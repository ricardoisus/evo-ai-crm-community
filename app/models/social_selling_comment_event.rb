# Comentário com a palavra-chave (venda/vendas) numa publicação ou anúncio da conta do Instagram da caixa
# (SocialSelling::CommentTrigger). Idempotência por comentário: (inbox_id, comment_id) é único.
class SocialSellingCommentEvent < ApplicationRecord
  STATUSES = %w[recebido enviando enviado falhou incerto ignorado iniciado].freeze
  # Já recebeu (ou pode ter recebido) a resposta privada: o mesmo perfil não recebe outra.
  REPLIED = %w[enviando enviado incerto iniciado].freeze
  PRIVATE_REPLY_WINDOW = 7.days # a Meta só aceita resposta privada a comentário de até 7 dias

  belongs_to :inbox
  belongs_to :conversation, optional: true

  validates :comment_id, :igsid, presence: true
  validates :status, inclusion: { in: STATUSES }

  def postback_payload
    "#{SocialSelling::CommentTrigger::PAYLOAD_PREFIX}#{id}"
  end
end
