# frozen_string_literal: true

# Nome exibido do contato do Instagram, como no Direct: o nome do perfil e,
# quando o Instagram não devolve nome, o @usuário.
module Instagram::ContactDisplayName
  HAIKUNATOR_FORMAT = /\A[a-z]+-[a-z]+-\d+\z/

  module_function

  def from_profile(profile)
    profile = (profile || {}).with_indifferent_access
    name = profile['name'].to_s.strip
    return name if name.present?

    username = profile['username'].to_s.strip.delete_prefix('@')
    username.present? ? "@#{username}" : nil
  end

  # Nome vazio, apelido aleatório do Haikunator ou o próprio id numérico do Instagram.
  def placeholder?(name, source_id: nil)
    value = name.to_s.strip
    return true if value.blank?
    return true if source_id.present? && value == source_id.to_s

    value.match?(HAIKUNATOR_FORMAT) || value.match?(/\A\d{8,}\z/)
  end

  # Só sobrescreve nome ausente/aleatório: nunca o que a equipe editou.
  def apply(contact, profile, source_id: nil)
    display = from_profile(profile)
    return false if display.blank? || contact.blank?
    return false unless placeholder?(contact.name, source_id: source_id)
    return false if contact.name == display

    contact.update!(name: display)
  end
end
