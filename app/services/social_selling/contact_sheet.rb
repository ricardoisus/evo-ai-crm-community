require 'vips'

# Mosaico (contact sheet) das imagens do perfil para a triagem: foto de perfil + até 9 posts numa grade, cada quadro
# reduzido e numerado, num ÚNICO JPEG com teto de tamanho. Antes as imagens iam uma a uma, em data URL do tamanho
# original, e parte das triagens estourava o limite do corpo do processor (processor_400_body_too_large, 10/12/2026).
# Imagem que não decodifica é pulada. Usa libvips (gem image_processing/ruby-vips; pacote `vips` na imagem Docker).
class SocialSelling::ContactSheet
  Result = Struct.new(:data_url, :captions, :bytesize, :width, :height, keyword_init: true)

  COLUMNS = 4
  SHIM = 6
  # Do maior quadro (mosaico de ~1200 px de largura) ao menor, e da melhor qualidade à pior, até caber no teto.
  TILES = [294, 240, 196, 160].freeze
  QUALITIES = [80, 68, 56, 45].freeze
  MAX_BYTES = 350_000
  BACKGROUND = [255, 255, 255].freeze

  # items: [{ caption: 'foto de perfil', url: 'data:image/...;base64,...' }, ...] na ordem dos quadros.
  # Retorna Result (data_url JPEG, legendas dos quadros mantidos) ou nil se nenhuma imagem decodificar.
  def self.build(items)
    new(items).build
  end

  def initialize(items)
    @items = Array(items).filter_map do |item|
      bytes = decode(item[:url])
      { caption: item[:caption].to_s, bytes: bytes } if bytes.present?
    end
  end

  def build
    last = nil
    TILES.each do |tile|
      frames = @items.filter_map { |item| frame(item, tile) }
      return nil if frames.empty?

      frames = frames.each_with_index.map { |(img, caption), i| [label(img, i + 1), caption] }

      sheet = Vips::Image.arrayjoin(frames.map(&:first), across: [COLUMNS, frames.size].min, shim: SHIM,
                                                         background: BACKGROUND)
      QUALITIES.each do |q|
        jpeg = sheet.jpegsave_buffer(Q: q, strip: true, optimize_coding: true)
        last = result(jpeg, frames, sheet)
        return last if jpeg.bytesize <= MAX_BYTES
      end
    end
    last
  end

  private

  def result(jpeg, frames, sheet)
    Result.new(data_url: "data:image/jpeg;base64,#{Base64.strict_encode64(jpeg)}", captions: frames.map(&:last),
               bytesize: jpeg.bytesize, width: sheet.width, height: sheet.height)
  end

  # [quadro tile x tile em sRGB de 3 bandas, legenda] ou nil se a imagem não decodificar.
  def frame(item, tile)
    img = Vips::Image.thumbnail_buffer(item[:bytes], tile, height: tile, crop: :centre)
    img = img.flatten(background: BACKGROUND) if img.has_alpha?
    img = img.colourspace(:srgb) unless img.interpretation == :srgb && img.bands == 3
    img = img.extract_band(0, n: 3) if img.bands > 3
    img = img.gravity(:centre, tile, tile, extend: :white) if img.width != tile || img.height != tile
    img = img.cast(:uchar)
    img.avg # força a decodificação aqui: arquivo truncado/corrompido falha neste ponto, não no mosaico
    [img, item[:caption]]
  rescue Vips::Error
    nil
  end

  # Nº do quadro no canto (1 = primeiro item). Sem fonte/pango na libvips: segue sem número.
  def label(img, number)
    text = Vips::Image.text(number.to_s, font: 'sans bold', dpi: [img.width / 3, 60].max)
    w = text.width + 10
    h = text.height + 6
    img = img.draw_rect([0, 0, 0], 0, 0, w, h, fill: true)
    mask = text.embed(5, 3, img.width, img.height)
    mask.ifthenelse([255, 255, 255], img, blend: true).cast(:uchar)
  rescue Vips::Error
    img
  end

  def decode(url)
    head, data = url.to_s.split(',', 2)
    return if data.blank? || !head.to_s.start_with?('data:image/')

    head.include?(';base64') ? Base64.decode64(data) : CGI.unescape(data)
  rescue StandardError
    nil
  end
end
