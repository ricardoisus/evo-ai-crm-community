require 'rails_helper'

RSpec.describe 'Social Selling: regras' do
  describe SocialSelling::OpeningWriter do
    it 'aceita a abertura aprovada por Ricardo' do
      text = "Oi, Ana!\n\nVi que você chegou por aqui, seja muito bem-vinda!\n\nHoje você trabalha com revendedoras?"
      expect(described_class.invalid_reason(text)).to be_nil
    end

    it 'recusa alternativa, pergunta fora do tema, conteúdo proibido e texto sem parágrafos' do
      expect(described_class.invalid_reason("Oi!\n\nHoje você trabalha com revendedoras ou ainda não?")).to eq('alternativa')
      expect(described_class.invalid_reason("Oi!\n\nTudo bem com você?")).to eq('pergunta_fora_do_tema')
      expect(described_class.invalid_reason("Oi!\n\nTemos reunião amanhã.\n\nHoje você trabalha com revendedoras?")).to eq('conteudo_proibido')
      expect(described_class.invalid_reason('Oi! Hoje você trabalha com revendedoras?')).to eq('sem_paragrafos')
    end

    it 'texto padrão de boas-vindas para novo seguidor' do
      p = SocialSellingProspect.new(username: 'x', origin: 'novo_seguidor', display_name: 'Carla Souza')
      text = described_class.default_text(p)
      expect(text).to start_with("Oi, Carla!\n\n")
      expect(described_class.invalid_reason(text)).to be_nil
    end
  end

  describe SocialSelling::Decision do
    it 'aborda pessoa física qualificada e recusa par/concorrente e falta de dados' do
      expect(described_class.call({ 'fonte' => 'descricao_manual', 'classe' => 'inconclusivo', 'decisao' => 'abordar',
                                    'motivo_decisao' => 'Engenheiro com perfil cuidado' }).first).to be(true)
      expect(described_class.call({ 'fonte' => 'business_discovery', 'classe' => 'inconclusivo', 'decisao' => 'abordar',
                                    'motivo_decisao' => 'Agência de marketing digital' }).first).to be(false)
      expect(described_class.call({ 'fonte' => 'sem_dados', 'classe' => 'inconclusivo' }).first).to be(false)
      expect(described_class.call({ 'fonte' => 'sem_dados' }, force: true).first).to be(true)
    end
  end

  describe SocialSellingSetting do
    let(:setting) { SocialSellingSetting.new(config: {}) }

    it 'horário comercial em Brasília e próximo horário útil' do
      expect(setting.in_business_hours?(Time.zone.parse('2026-12-10 15:00 UTC'))).to be(true)  # 12h
      expect(setting.in_business_hours?(Time.zone.parse('2026-12-11 00:30 UTC'))).to be(false) # 21h30
      nxt = setting.business_time(Time.zone.parse('2026-12-11 00:30 UTC'))
      expect([nxt.day, nxt.hour]).to eq([11, 8])
    end

    it 'valida limites e textos' do
      setting.config = { 'hours_start' => 22, 'hours_end' => 8 }
      expect(setting).not_to be_valid
    end
  end

  describe SocialSellingProspect do
    it 'normaliza @, link do perfil e caixa' do
      expect(described_class.normalize('@Ana.Joias')).to eq('ana.joias')
      expect(described_class.normalize('https://www.instagram.com/ana.joias/?hl=pt')).to eq('ana.joias')
    end
  end
end

RSpec.describe SocialSelling::Triage do
  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:setting) { SocialSellingSetting.create!(inbox: box, config: { 'ig_business_id' => '1' }) }

  it 'simulação (origem teste) não lê o perfil real e usa só a descrição' do
    p = SocialSellingProspect.new(inbox: box, username: 'oricardohenrique_', origin: 'teste', profile_notes: 'Engenheiro, fotos de família')
    expect_any_instance_of(SocialSelling::ProfileFetcher).not_to receive(:fetch)
    llm = instance_double(SocialSelling::Llm, last_usage: nil)
    allow(SocialSelling::Llm).to receive(:new).and_return(llm)
    expect(llm).to receive(:chat) do |messages, **|
      expect(messages.last[:content].first[:text]).to include('Engenheiro, fotos de família')
      { 'classe' => 'inconclusivo', 'decisao' => 'abordar', 'motivo_decisao' => 'Engenheiro' }
    end
    dossier = described_class.new(setting).call(p)
    expect(dossier['fonte']).to eq('simulacao')
    expect(dossier['decisao']).to eq('abordar')
    expect(SocialSelling::OpeningWriter.default_text(p)).to include('Vi que você chegou por aqui')
  end
end
