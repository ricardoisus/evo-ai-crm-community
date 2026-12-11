class Instagram::WebhooksBaseService
  attr_reader :channel

  def initialize(channel)
    @channel = channel
  end

  private

  def inbox_channel(_instagram_id)
    @inbox = ::Inbox.find_by(channel: @channel)
  end

  def find_or_create_contact(user)
    @contact_inbox = @inbox.contact_inboxes.where(source_id: user['id']).first
    @contact = @contact_inbox.contact if @contact_inbox

    if @contact
      sync_instagram_name(user)
      update_instagram_profile_link(user)
      sync_instagram_avatar(user)
      return
    end

    @contact_inbox = @inbox.channel.create_contact_inbox(
      user['id'], Instagram::ContactDisplayName.from_profile(user)
    )

    @contact = @contact_inbox.contact
    sync_instagram_name(user)
    update_instagram_profile_link(user)
    sync_instagram_avatar(user)
  end

  # Contatos criados sem nome ficam com um apelido aleatório (ou o id numérico).
  # Troca pelo nome do perfil, ou pelo @usuário, assim que o Instagram devolver.
  def sync_instagram_name(user)
    Instagram::ContactDisplayName.apply(@contact, user, source_id: @contact_inbox&.source_id)
  end

  def update_instagram_profile_link(user)
    return unless user['username']

    instagram_attributes = build_instagram_attributes(user)
    @contact.update!(additional_attributes: @contact.additional_attributes.merge(instagram_attributes))
  end

  def build_instagram_attributes(user)
    attributes = {
      # TODO: Remove this once we show the social_instagram_user_name in the UI instead of the username
      'social_profiles': { 'instagram': user['username'] },
      'social_instagram_user_name': user['username']
    }

    # Add optional attributes if present
    optional_fields = %w[
      follower_count
      is_user_follow_business
      is_business_follow_user
      is_verified_user
    ]

    optional_fields.each do |field|
      next if user[field].nil?

      attributes["social_instagram_#{field}"] = user[field]
    end

    attributes
  end

  def sync_instagram_avatar(user)
    return if @contact.avatar.attached?

    profile_pic_url = user['profile_pic'].presence || user['profile_picture_url'].presence
    Avatar::AvatarFromUrlJob.perform_later(@contact, profile_pic_url) if profile_pic_url
  end
end
