# Lê o perfil público de uma conta Business/Creator pela Graph API (business_discovery) a partir do
# Instagram profissional da caixa (config ig_business_id) com o token SOCIAL_SELLING_GRAPH_TOKEN.
# Perfil pessoal, fechado ou inexistente: a Graph API recusa -> { 'erro' => ... } (nunca inventa).
# A descrição manual do perfil (profile_notes) é a alternativa visível na tela.
class SocialSelling::ProfileFetcher
  GRAPH = 'https://graph.facebook.com/v21.0'.freeze
  MAX_GRID = 9

  def self.token
    ENV.fetch('SOCIAL_SELLING_GRAPH_TOKEN', '').presence
  end

  def self.available?(setting)
    token.present? && setting[:ig_business_id].present?
  end

  def initialize(setting)
    @setting = setting
  end

  def fetch(username)
    return { 'erro' => 'sem_token_graph' } unless self.class.available?(@setting)

    fields = "business_discovery.username(#{username}){username,name,biography,website,followers_count,profile_picture_url," \
             'media_count,media.limit(12){caption,media_type,timestamp,media_url,thumbnail_url}}'
    uri = URI("#{GRAPH}/#{@setting[:ig_business_id]}")
    uri.query = URI.encode_www_form(fields: fields, access_token: self.class.token)
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 30) do |http|
      http.request(Net::HTTP::Get.new(uri))
    end
    body = begin
      JSON.parse(res.body)
    rescue StandardError
      {}
    end
    return body['business_discovery'] if res.is_a?(Net::HTTPSuccess) && body['business_discovery']

    { 'erro' => "graph_#{res.code}", 'detalhe' => body.dig('error', 'message').to_s.first(160) }
  rescue StandardError => e
    { 'erro' => "graph_#{e.class.name.demodulize.underscore}" }
  end

  # Número de seguidores da própria conta (Graph API oficial, sem risco): base da detecção de seguidores novos.
  # nil quando não há token/ig_business_id ou a Graph API falha.
  def followers_count
    return unless self.class.available?(@setting)

    uri = URI("#{GRAPH}/#{@setting[:ig_business_id]}")
    uri.query = URI.encode_www_form(fields: 'followers_count', access_token: self.class.token)
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) do |http|
      http.request(Net::HTTP::Get.new(uri))
    end
    return unless res.is_a?(Net::HTTPSuccess)

    count = JSON.parse(res.body)['followers_count']
    count.is_a?(Integer) ? count : nil
  rescue StandardError
    nil
  end

  # Foto de perfil + até MAX_GRID imagens do grid, como data URL (a CDN do Instagram expira e bloqueia o provedor),
  # cada uma com a legenda do seu quadro no mosaico ('foto de perfil', 'post N' = N-ésimo post do mais recente).
  # O perfil lido pelo navegador (gateway) já traz data: URL: usada como vem.
  def image_items(profile)
    items = [{ caption: 'foto de perfil', url: profile['profile_picture_url'] }] +
            Array(profile.dig('media', 'data')).first(MAX_GRID).each_with_index.map do |m, i|
              { caption: "post #{i + 1}", url: m['thumbnail_url'] || m['media_url'] }
            end
    items.select { |item| item[:url].present? }.filter_map do |item|
      url = data_url(item[:url])
      item.merge(url: url) if url
    end
  end

  # Todas as imagens do perfil num único JPEG (SocialSelling::ContactSheet); nil se nenhuma decodificar.
  def contact_sheet(profile)
    SocialSelling::ContactSheet.build(image_items(profile))
  end

  private

  def data_url(url)
    return url if url.to_s.start_with?('data:image/')

    uri = URI(url)
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 5, read_timeout: 15) do |http|
      http.request(Net::HTTP::Get.new(uri))
    end
    return unless res.is_a?(Net::HTTPSuccess) && res.body.bytesize < 8_000_000

    "data:#{res['Content-Type'].presence || 'image/jpeg'};base64,#{Base64.strict_encode64(res.body)}"
  rescue StandardError
    nil
  end
end
