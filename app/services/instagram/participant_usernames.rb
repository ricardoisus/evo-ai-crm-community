# frozen_string_literal: true

# Mapa id -> @usuario dos participantes das conversas do canal. Serve de plano B quando
# o perfil por id responde erro (o Instagram devolve 500 para contatos sem interação recente).
class Instagram::ParticipantUsernames
  MAX_PAGES = 10
  CACHE_TTL = 10.minutes

  def initialize(inbox:)
    @inbox = inbox
  end

  def call
    Rails.cache.fetch("instagram/participant_usernames/#{@inbox.id}", expires_in: CACHE_TTL) { fetch_all }
  end

  private

  def fetch_all
    usernames = {}
    url = first_url
    MAX_PAGES.times do
      break if url.blank?

      response = HTTParty.get(url, headers: headers, open_timeout: 5, read_timeout: 20)
      break unless response.success?

      body = JSON.parse(response.body)
      collect(body['data'], usernames)
      url = body.dig('paging', 'next')
    end
    usernames
  rescue JSON::ParserError, Net::OpenTimeout, Net::ReadTimeout, HTTParty::Error
    usernames || {}
  end

  def collect(conversations, usernames)
    Array(conversations).each do |conversation|
      Array(conversation.dig('participants', 'data')).each do |participant|
        usernames[participant['id']] = participant['username'] if participant['id'] && participant['username'].present?
      end
    end
  end

  def hub?
    MetaBaseUrl.enabled?
  end

  def first_url
    fields = 'platform=instagram&fields=participants&limit=50'
    return "#{MetaBaseUrl.for(:instagram)}/me/conversations?#{fields}" if hub?

    version = GlobalConfigService.load('INSTAGRAM_API_VERSION', 'v23.0')
    "https://graph.instagram.com/#{version}/me/conversations?#{fields}&access_token=#{@inbox.channel.access_token}"
  end

  def headers
    return {} unless hub?

    { 'Authorization' => "Bearer #{(@inbox.channel.evolution_hub_meta || {})['channel_token']}" }
  end
end
