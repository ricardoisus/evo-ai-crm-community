require 'rails_helper'
require 'webmock/rspec'

# Mosaico das imagens do perfil (correção do processor_400_body_too_large, 10/12/2026): foto + até 9 posts num único
# JPEG com teto de tamanho; imagem que não decodifica é pulada; a triagem manda ao modelo UMA imagem só.
RSpec.describe SocialSelling::ContactSheet do
  def data_url(img, format = :jpeg)
    buffer = format == :png ? img.pngsave_buffer : img.jpegsave_buffer(Q: 95)
    "data:image/#{format};base64,#{Base64.strict_encode64(buffer)}"
  end

  # Ruído não comprime: o pior caso para o tamanho do JPEG.
  def noise(size = 1080)
    Vips::Image.gaussnoise(size, size, sigma: 80, mean: 128).bandjoin([Vips::Image.gaussnoise(size, size, sigma: 80, mean: 128)] * 2)
               .cast(:uchar)
  end

  def decode(result)
    Vips::Image.new_from_buffer(Base64.decode64(result.data_url.split(',', 2).last), '')
  end

  let(:items) do
    [{ caption: 'foto de perfil', url: data_url(noise(320)) }] +
      (1..9).map { |i| { caption: "post #{i}", url: data_url(noise) } }
  end

  it 'junta foto de perfil + 9 posts num único JPEG em grade de 4 colunas, abaixo do teto' do
    sheet = described_class.build(items)
    expect(sheet.captions).to eq(['foto de perfil'] + (1..9).map { |i| "post #{i}" })
    expect(sheet.data_url).to start_with('data:image/jpeg;base64,')
    expect(sheet.bytesize).to be <= described_class::MAX_BYTES
    img = decode(sheet)
    expect([img.width, img.height].max).to be <= 1200
    expect(img.width).to be > img.height # 4 colunas x 3 linhas
    expect(img.bands).to eq(3)
  end

  it 'pula imagem que não decodifica (e data URL que não é imagem) sem perder as outras' do
    bad = [{ caption: 'post 1', url: 'data:image/jpeg;base64,AAAA' },
           { caption: 'post 2', url: 'https://cdn.example/x.jpg' },
           { caption: 'post 3', url: "data:image/jpeg;base64,#{Base64.strict_encode64(Vips::Image.black(50, 50).jpegsave_buffer[0, 120])}" }]
    sheet = described_class.build([items.first] + bad + [items.last])
    expect(sheet.captions).to eq(['foto de perfil', 'post 9'])
    expect(decode(sheet).width).to be < decode(described_class.build(items)).width
  end

  it 'aceita PNG com transparência e imagem em tons de cinza' do
    rgba = Vips::Image.black(100, 60, bands: 4).cast(:uchar)
    gray = Vips::Image.black(80, 80).add(200).cast(:uchar)
    sheet = described_class.build([{ caption: 'foto de perfil', url: data_url(rgba, :png) },
                                   { caption: 'post 1', url: data_url(gray, :png) }])
    expect(sheet.captions.size).to eq(2)
    expect(decode(sheet).bands).to eq(3)
  end

  it 'numera o quadro no canto com dígitos de bitmap (a imagem de produção não tem fontes)' do
    gray = Vips::Image.black(300, 300).add(128).cast(:uchar)
    expect(Vips::Image).not_to receive(:text)
    sheet = described_class.build((1..10).map { |i| { caption: "q#{i}", url: data_url(gray, :png) } })
    img = decode(sheet).extract_band(0)
    tile = described_class::TILES.first + described_class::SHIM
    corner = ->(x, y) { img.crop(x, y, 20, 24) }
    [[0, 0], [tile, 0], [0, 2 * tile]].each do |x, y| # quadros 1, 2 e 9 (10 tem dois dígitos)
      expect(corner.call(x, y).min).to be < 40
      expect(corner.call(x, y).max).to be > 215
    end
    expect(img.crop(tile / 2, tile / 2, 20, 20).avg).to be_within(10).of(128) # centro intacto
  end

  it 'nil quando nenhuma imagem decodifica' do
    expect(described_class.build([{ caption: 'post 1', url: 'data:image/jpeg;base64,AAAA' }])).to be_nil
    expect(described_class.build([])).to be_nil
  end

  describe 'na triagem' do
    let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
    let(:setting) { SocialSellingSetting.create!(inbox: box, enabled: true, config: { 'ig_business_id' => '17841' }) }
    let(:llm) { instance_double(SocialSelling::Llm, last_usage: nil) }
    let(:prospect) { SocialSellingProspect.create!(inbox: box, username: 'ana.semijoias', origin: 'novo_seguidor') }

    before do
      allow(SocialSelling::Llm).to receive(:new).and_return(llm)
      allow(SocialSelling::ProfileFetcher).to receive(:token).and_return('tok')
      media = items.drop(1).each_with_index.map do |_item, i|
        { 'caption' => i == 1 ? '' : "Coleção #{i + 1}", 'media_url' => "https://cdn.test/#{i}.jpg" }
      end
      body = { business_discovery: { username: 'ana.semijoias', name: 'Ana', biography: 'Semijoias',
                                     profile_picture_url: 'https://cdn.test/pic.jpg', media: { data: media } } }
      stub_request(:get, %r{graph.facebook.com/v21.0/17841\?})
        .to_return(status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
      stub_request(:get, 'https://cdn.test/pic.jpg')
        .to_return(status: 200, body: Base64.decode64(items.first[:url].split(',', 2).last), headers: { 'Content-Type' => 'image/jpeg' })
      items.drop(1).each_with_index do |item, i|
        stub_request(:get, "https://cdn.test/#{i}.jpg").to_return(status: 200, body: Base64.decode64(item[:url].split(',', 2).last))
      end
      stub_request(:get, 'https://cdn.test/3.jpg').to_return(status: 200, body: 'not an image') # pulada
    end

    it 'manda UMA imagem (o mosaico) com a legenda dos quadros; legendas dos posts seguem como texto' do
      payload = nil
      expect(llm).to receive(:chat) do |messages, **|
        payload = messages
        { 'classe' => 'vende_sem_revenda', 'decisao' => 'abordar', 'motivo_decisao' => 'Loja' }
      end
      dossier = SocialSelling::Triage.new(setting).call(prospect)

      content = payload.last[:content]
      images = content.select { |c| c[:type] == 'image_url' }
      expect(images.size).to eq(1)
      expect(images.first[:image_url][:url]).to start_with('data:image/jpeg;base64,')
      expect(payload.to_json.bytesize).to be < 600_000
      text = content.first[:text]
      expect(text).to include('mosaico com 9 quadro(s)', 'quadro 1 = foto de perfil', 'quadro 4 = post 3', 'quadro 5 = post 5')
      expect(text).to include('post 1: Coleção 1', 'post 3: Coleção 3')
      expect(text).not_to include('post 2:')
      expect(payload.first[:content]).to include('mosaico')
      expect(dossier['mosaico']).to include('quadros' => 9)
      expect(dossier['mosaico']['bytes']).to be <= described_class::MAX_BYTES
    end
  end
end
