require 'rails_helper'

# Ricardo, 11/12/2026: a Incon não usa travessão nas mensagens; o filtro é a garantia depois do prompt.
RSpec.describe SocialSelling::PlainText do
  describe '.clean' do
    it 'troca o travessão com espaços por vírgula' do
      expect(described_class.clean('A Joieria tem tudo a ver com esse modelo — vocês já trabalham com revendedoras?'))
        .to eq('A Joieria tem tudo a ver com esse modelo, vocês já trabalham com revendedoras?')
    end

    it 'trata travessão colado, meia-risca e várias ocorrências' do
      expect(described_class.clean("Retomando por aqui—a Incon ajuda – e muito — marcas")).to eq('Retomando por aqui, a Incon ajuda, e muito, marcas')
    end

    it 'usa hífen em intervalos numéricos' do
      expect(described_class.clean('de 10–20 revendedoras')).to eq('de 10-20 revendedoras')
    end

    it 'remove travessão solto no fim da linha e não mexe em hífen comum nem em texto sem travessão' do
      expect(described_class.clean("Oi! —\nTudo bem?")).to eq("Oi!\nTudo bem?")
      expect(described_class.clean('guarda-chuva e pré-venda')).to eq('guarda-chuva e pré-venda')
      expect(described_class.clean(nil)).to be_nil
    end
  end

  describe '.applies?' do
    it 'só vale para caixa com Social Selling configurado' do
      box = Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false)
      expect(described_class.applies?(box)).to be(false)
      expect(described_class.applies?(nil)).to be(false)
    end
  end

  # 14/12/2026: follow-ups do navegador saíam com travessão ("Retomando por aqui — a Incon...") porque o texto do modelo
  # ia direto ao gateway. O filtro agora vale no FollowupWriter e no último passo do Gateway.
  describe 'follow-up e gateway' do
    it 'o FollowupWriter entrega o texto sem travessão' do
      writer = SocialSelling::FollowupWriter.new(nil)
      expect(writer.send(:clean, "Retomando por aqui — a Incon ajuda marcas.\n\nVocês já trabalham com revendedoras?"))
        .to eq("Retomando por aqui, a Incon ajuda marcas.\n\nVocês já trabalham com revendedoras?")
    end

    it 'o Gateway limpa o texto antes de enviar' do
      gateway = SocialSelling::Gateway.allocate
      expect(gateway).to receive(:request) do |_verb, _path, body:, **|
        expect(body[:text]).to eq('Oi, tudo bem?')
        { 'status' => 'enviado' }
      end
      gateway.send_message(username: 'x', text: 'Oi — tudo bem?', idempotency_key: 'k')
    end
  end
end
