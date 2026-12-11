# frozen_string_literal: true

class Instagram::FetchContactAvatarJob < ApplicationJob
  queue_as :low

  TransientProfileError = Class.new(StandardError)

  retry_on Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, wait: :polynomially_longer, attempts: 5
  retry_on HTTParty::Error, wait: :polynomially_longer, attempts: 3
  retry_on TransientProfileError, wait: :polynomially_longer, attempts: 5

  def perform(contact_inbox_id)
    contact_inbox = find_contact_inbox(contact_inbox_id)
    return unless profile_incomplete_on_instagram_contact?(contact_inbox)

    response = Instagram::ContactProfileFetcher.new(inbox: contact_inbox.inbox).call(contact_inbox.source_id)
    return sync_from_conversations(contact_inbox) unless response.success?

    profile = JSON.parse(response.body)
    sync_name_and_handle(contact_inbox, profile)
    avatar_url = avatar_url_from(profile)
    return if contact_inbox.contact.avatar.attached?

    Avatar::AvatarFromUrlJob.perform_later(contact_inbox.contact, avatar_url) if avatar_url
  rescue JSON::ParserError => e
    Rails.logger.warn("[Instagram::FetchContactAvatarJob] Invalid profile response: #{e.message}")
  end

  private

  def find_contact_inbox(contact_inbox_id)
    ContactInbox.includes(:inbox, contact: :avatar_attachment).find_by(id: contact_inbox_id)
  end

  def profile_incomplete_on_instagram_contact?(contact_inbox)
    return false unless contact_inbox&.inbox&.instagram?

    contact = contact_inbox.contact
    !contact.avatar.attached? ||
      Instagram::ContactDisplayName.placeholder?(contact.name, source_id: contact_inbox.source_id)
  end

  def sync_name_and_handle(contact_inbox, profile)
    contact = contact_inbox.contact
    Instagram::ContactDisplayName.apply(contact, profile, source_id: contact_inbox.source_id)
    username = profile['username'].presence
    return unless username

    contact.update!(additional_attributes: (contact.additional_attributes || {}).merge(
                      'social_profiles' => { 'instagram' => username },
                      'social_instagram_user_name' => username
                    ))
  end

  # O perfil por id falha (HTTP 500/4xx) para contatos sem interação recente. O @usuario
  # ainda sai da lista de conversas do canal.
  def sync_from_conversations(contact_inbox)
    username = Instagram::ParticipantUsernames.new(inbox: contact_inbox.inbox).call[contact_inbox.source_id]
    if username.blank?
      Rails.logger.warn('[Instagram::FetchContactAvatarJob] Profile unavailable and no username in conversations')
      return
    end

    sync_name_and_handle(contact_inbox, { 'username' => username })
  end

  def avatar_url_from(profile)
    profile['profile_pic'].presence || profile['profile_picture_url'].presence
  end
end
