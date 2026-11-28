# frozen_string_literal: true

class WhatsappTrackingDestination < ApplicationRecord
  DATASET_FORMAT = /\A[0-9]{1,30}\z/
  CREDENTIAL_FORMAT = /\AWHATSAPP_TRACKING_META_[A-Z0-9_]{1,96}\z/

  belongs_to :inbox
  validate :readable_fields
  validate :unique_dataset
  validate :whatsapp_inbox

  private

  def unique_dataset
    return unless self.class.where(inbox_id: inbox_id, dataset_id: dataset_id).where.not(id: id).exists?

    errors.add(:base, 'Este dataset já está cadastrado nesta caixa.')
  end

  def readable_fields
    errors.add(:base, 'Informe um nome de até 120 caracteres.') unless name.to_s.length.between?(1, 120)
    errors.add(:base, 'O ID do dataset tem só números.') unless DATASET_FORMAT.match?(dataset_id.to_s)
    return if CREDENTIAL_FORMAT.match?(credential_ref.to_s)

    errors.add(:base, 'A referência da credencial começa com WHATSAPP_TRACKING_META_ e usa maiúsculas, números e _.')
  end

  def whatsapp_inbox
    errors.add(:base, 'A caixa precisa ser de WhatsApp.') unless inbox&.whatsapp?
  end
end
