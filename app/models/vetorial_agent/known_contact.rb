# Numbers that already talked to Vetorial before the agent. They are never
# treated as new contacts, whatever shape the provider gives the number.
class VetorialAgent::KnownContact < ApplicationRecord
  self.table_name = 'vetorial_agent_known_contacts'

  def self.key(phone)
    digits = phone.to_s.gsub(/\D/, '')
    # Brazilian mobiles appear with and without the ninth digit.
    return "55#{digits[2, 2]}#{digits[-8..]}" if digits.start_with?('55') && digits.length.between?(12, 13)

    digits
  end

  def self.import(deployment, phones)
    keys = phones.map { |phone| key(phone) }.select { |value| value.length.between?(8, 15) }.uniq
    return 0 if keys.empty?

    rows = keys.map { |value| { deployment_id: deployment.id, phone_key: value, created_at: Time.current } }
    insert_all(rows, unique_by: 'vetorial_known_contact_phone').length # rubocop:disable Rails/SkipsModelValidations
  end

  def self.known?(deployment, phone)
    exists?(deployment_id: deployment.id, phone_key: key(phone))
  end
end
