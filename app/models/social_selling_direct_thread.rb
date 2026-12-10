# Conversa que já existe no Direct do Instagram de uma caixa do Social Selling (SocialSelling::DirectSync).
class SocialSellingDirectThread < ApplicationRecord
  belongs_to :inbox

  validates :username, presence: true, uniqueness: { scope: :inbox_id }

  before_validation { self.username = SocialSellingProspect.normalize(username) }
end
