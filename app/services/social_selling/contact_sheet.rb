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
  GLYPHS = {
    '0' => %w[01110 10001 10011 10101 11001 10001 01110], '1' => %w[00100 01100 00100 00100 00100 00100 01110],
    '2' => %w[01110 10001 00001 00010 00100 01000 11111], '3' => %w[11110 00001 00001 01110 00001 00001 11110],
    '4' => %w[00010 00110 01010 10010 11111 00010 00010], '5' => %w[11111 10000 11110 00001 00001 10001 01110],
    '6' => %w[00110 01000 10000 11110 10001 10001 01110], '7' => %w[11111 00001 00010 00100 01000 01000 01000],
    '8' => %w[01110 10001 10001 01110 10001 10001 01110], '9' => %w[01110 10001 10001 01111 00001 00010 01100]
  }.freeze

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

  # Nº do quadro no canto (1 = primeiro item), em dígitos de bitmap 5x7: a imagem de produção não tem fontes
  # (Vips::Image.text sai como caixas vazias), então nada depende de fontconfig/pango.
  def label(img, number)
    mask = digits_mask(number.to_s, [img.width / 75, 2].max)
    pad = mask.height / 5
    img = img.draw_rect([0, 0, 0], 0, 0, mask.width + (2 * pad), mask.height + (2 * pad), fill: true)
    mask.embed(pad, pad, img.width, img.height).ifthenelse([255, 255, 255], img).cast(:uchar)
  rescue Vips::Error
    img
  end

  def digits_mask(text, scale)
    rows = Array.new(7) { [] }
    text.each_char.with_index do |char, i|
      GLYPHS.fetch(char).each_with_index do |row, y|
        rows[y].concat(row.chars.map { |bit| bit == '1' ? 255 : 0 })
        rows[y] << 0 if i < text.size - 1
      end
    end
    Vips::Image.new_from_array(rows).cast(:uchar).zoom(scale, scale)
  end

  def decode(url)
    head, data = url.to_s.split(',', 2)
    return if data.blank? || !head.to_s.start_with?('data:image/')

    head.include?(';base64') ? Base64.decode64(data) : CGI.unescape(data)
  rescue StandardError
    nil
  end
end
