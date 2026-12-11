require 'rails_helper'
require 'webmock/rspec'

# Abertura e follow-up personalizados (pedido de Ricardo em 10/12/2026).
RSpec.describe 'Social Selling: abertura e follow-up personalizados' do
  include ActiveJob::TestHelper

  let(:box) { Inbox.create!(name: 'inconvendas', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:user) { User.create!(name: 'Ricardo', email: "r#{SecureRandom.hex(3)}@ex.com") }
  let(:bot) { AgentBot.create!(name: 'Agente Incon', outgoing_url: 'http://evo_processor:8000/api/v1/a2a/x', bot_provider: 'evo_ai', api_key: 'k') }
  let!(:abi) { AgentBotInbox.create!(inbox: box, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending]) }
  let(:setting) do
    SocialSellingSetting.create!(inbox: box, enabled: true, config: { 'sender_user_id' => user.id, 'opening_interval_min' => [3, 8] })
  end
  let(:noon) { Time.zone.parse('2026-12-10 15:00:00 UTC') }
  let(:la_dossier) do
    { 'fonte' => 'business_discovery', 'classe' => 'vende_sem_revenda', 'segmento' => 'moda', 'decisao' => 'abordar',
      'nome_perfil' => 'L&A Variedades', 'bio' => 'Moda feminina, infantil e semijoias', 'sinais' => [] }
  end
  let(:la_message) do
    "Oi, tudo bem?\n\nAchei legal que vocês trabalham com uma variedade interessante de produtos, incluindo semijoias.\n\n" \
      'Hoje o pedido é diretamente com vocês ou vocês também trabalham com revendedor?'
  end
  let(:llm) { instance_double(SocialSelling::Llm, last_usage: nil) }

  def prospect(attrs = {})
    SocialSellingProspect.create!({ inbox: box, username: 'la_variedades7313', origin: 'seguidor_existente',
                                    display_name: 'L&A Variedades', dossier: la_dossier, status: 'triado',
                                    decision: 'abordar' }.merge(attrs))
  end

  def ig_contact(username, name: 'Ana Souza')
    contact = Contact.create!(name: name, additional_attributes: { 'social_instagram_user_name' => username })
    ci = ContactInbox.create!(inbox: box, contact: contact, source_id: SecureRandom.hex(6))
    [contact, ci]
  end

  before do
    stub_request(:post, %r{http://evo_processor:8000/api/v1/sessions/}).to_return(status: 201, body: '{}')
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(AgentBotListener.instance).to receive(:message_created)
    allow(SocialSelling::Llm).to receive(:new).and_return(llm)
    travel_to noon
  end

  describe SocialSelling::OpeningWriter do
    let(:writer) { described_class.new(setting) }

    it 'aceita o exemplo de Ricardo para a L&A (marca: "Oi, tudo bem?" e alternativa permitida)' do
      expect(described_class.invalid_reason(la_message, classe: 'vende_sem_revenda', tipo: 'marca_loja', name: nil,
                                                        observacao: 'variedade de produtos, incluindo semijoias')).to be_nil
    end

    it 'nunca tira nome de pessoa de nome de loja' do
      expect(described_class.person_name(SocialSellingProspect.new(display_name: 'L&A Variedades'))).to be_nil
      expect(described_class.person_name(SocialSellingProspect.new(display_name: 'Loja da Ana'))).to be_nil
      expect(described_class.person_name(SocialSellingProspect.new(display_name: 'Lu'))).to be_nil
      expect(described_class.person_name(SocialSellingProspect.new(display_name: 'carla souza'))).to eq('Carla')
      bad = "Oi, La!\n\nVi que vocês vendem moda feminina e semijoias.\n\nHoje vocês trabalham com revendedoras?"
      expect(described_class.invalid_reason(bad, classe: 'vende_sem_revenda', tipo: 'marca_loja', name: nil,
                                                 observacao: 'vendem moda feminina e semijoias')).to eq('nome_invalido')
    end

    it 'exige observação concreta: só saudação + boas-vindas + pergunta é recusado' do
      dry = "Oi, Carla!\n\nVi que você chegou por aqui, seja muito bem-vinda!\n\nHoje você trabalha com revendedoras?"
      expect(described_class.invalid_reason(dry, classe: 'inconclusivo', tipo: 'pessoal', name: 'Carla', observacao: '', welcome: true)).to eq('sem_observacao')
      seco = "Oi, La!\n\nAqui é da Incon.\n\nHoje você trabalha com revendedoras?"
      expect(described_class.invalid_reason(seco, classe: 'inconclusivo', tipo: 'marca_loja', name: nil, observacao: '')).not_to be_nil
    end

    it 'sem boas-vindas para quem não é novo seguidor, sem @ e sem empilhar observações' do
      args = { classe: 'vende_sem_revenda', tipo: 'pessoal', name: 'Jessica', observacao: 'bio cita a marca Maria Flor' }
      welcome = "Oi, Jessica!\n\nVi que você chegou por aqui, seja muito bem-vinda!\n\nQue legal a Maria Flor Semijoias!\n\n" \
                'Hoje a Maria Flor trabalha com revendedoras?'
      expect(described_class.invalid_reason(welcome, **args)).to eq('boas_vindas_indevida')
      expect(described_class.invalid_reason(welcome, **args, welcome: true)).to be_nil
      arroba = "Oi, Jessica!\n\nQue legal a @mariaflorsemijoias_!\n\nHoje a Maria Flor trabalha com revendedoras?"
      expect(described_class.invalid_reason(arroba, **args)).to eq('arroba')
      longa = "Oi, Jessica!\n\nQue legal a Maria Flor Semijoias!\n\nSemijoia é um mercado que eu acompanho muito.\n\n" \
              'Hoje a Maria Flor trabalha com revendedoras?'
      expect(described_class.invalid_reason(longa, **args)).to eq('paragrafos')
    end

    it 'recusa vida pessoal e comentário sobre perfil privado; "Cristo" não é primeiro nome' do
      args = { classe: 'inconclusivo', tipo: 'pessoal', name: 'Márcia', observacao: 'bio traz casada e perfil privado' }
      text = "Oi, Márcia, tudo bem?\n\nVi que o perfil está privado e a bio traz apenas casada.\n\nHoje você trabalha com revendedoras?"
      expect(described_class.invalid_reason(text, **args)).to eq('descreve_o_perfil')
      familia = "Oi, Márcia, tudo bem?\n\nQue bonito ver uma mãe casada e empreendendo.\n\nHoje você trabalha com revendedoras?"
      expect(described_class.invalid_reason(familia, **args)).to eq('vida_pessoal')
      expect(described_class.person_name(SocialSellingProspect.new(display_name: 'Cristo Leandro'))).to be_nil
      expect(described_class.person_name(SocialSellingProspect.new(display_name: 'Márcia  Reis'))).to eq('Márcia')
    end

    it 'recusa abertura que descreve o perfil (bio, foto, aparência): soa stalker (Ricardo, 11/12/2026)' do
      args = { classe: 'vende_sem_revenda', tipo: 'pessoal_com_marca', name: 'Jessica', observacao: 'a marca Maria Flor Semijoias' }
      stalker = "Oi, Jessica!\n\nVi que a bio cita a Maria Flor Semijoias e a foto de perfil mostra você em um ambiente de loja, " \
                "com aparência bem cuidada.\n\nHoje a Maria Flor Semijoias trabalha com revendedoras?"
      expect(described_class.invalid_reason(stalker, **args)).to eq('descreve_o_perfil')
      expect(described_class.invalid_reason(stalker)).to eq('descreve_o_perfil')
      natural = "Oi, Jessica, tudo bem?\n\nQue legal a Maria Flor Semijoias!\n\n" \
                'Hoje vocês vendem mais direto ou também trabalham com revendedoras?'
      expect(described_class.invalid_reason(natural, **args)).to be_nil
      expect(described_class::VERSION).to eq(3)
    end

    it 'quem já recruta revendedoras não é perguntado se trabalha com revendedoras' do
      text = "Oi, tudo bem?\n\nVi que vocês estão chamando novas revendedoras.\n\nHoje vocês trabalham com revendedoras?"
      expect(described_class.invalid_reason(text, classe: 'vende_com_revendedoras', tipo: 'marca_loja', name: nil,
                                                  observacao: 'chamando novas revendedoras')).to eq('pergunta_ja_respondida')
      ok = "Oi, tudo bem?\n\nVi que vocês estão chamando novas revendedoras.\n\nComo está a entrada de gente nova aí?"
      expect(described_class.invalid_reason(ok, classe: 'vende_com_revendedoras', tipo: 'marca_loja', name: nil,
                                                observacao: 'chamando novas revendedoras')).to be_nil
    end

    it 'gera pelo modelo, grava a versão e manda o histórico da conversa quando houver' do
      contact, ci = ig_contact('la_variedades7313')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi, vi o post de vocês', sender: contact, created_at: noon - 1.hour)
      p = prospect(conversation: conv, contact: contact)
      expect(llm).to receive(:chat) do |messages, **opts|
        expect(opts[:schema]).to be_present
        expect(messages.last[:content]).to include('Oi, vi o post de vocês').and include('L&A Variedades').and include('(nenhum confiável)')
        { 'tipo_perfil' => 'marca_loja', 'nome_pessoa' => '', 'observacao' => 'variedade de produtos, incluindo semijoias',
          'mensagem' => la_message }
      end
      expect(writer.assign(p)).to eq(la_message)
      expect(p.dossier['abertura_versao']).to eq(described_class::VERSION)
      expect(described_class.current?(p)).to be(true)
    end

    it 'texto recusado duas vezes ou modelo fora: devolve nil (nada de texto padrão seco)' do
      allow(llm).to receive(:chat).and_return({ 'tipo_perfil' => 'marca_loja', 'nome_pessoa' => 'La', 'observacao' => 'x',
                                                'mensagem' => "Oi, La!\n\nAqui é da Incon.\n\nHoje você trabalha com revendedoras?" })
      expect(writer.call(prospect)).to be_nil
      allow(llm).to receive(:chat).and_raise(SocialSelling::Llm::Error, 'sem_agente')
      expect(writer.call(prospect(username: 'outra'))).to be_nil
    end

    it 'abertura antiga (sem versão) não é atual; editada à mão continua valendo' do
      old = prospect(opening_message: "Oi, La!\n\nAqui é da Incon.\n\nHoje você trabalha com revendedoras?")
      expect(described_class.current?(old)).to be(false)
      old.add_event('editado', 'Editado por Ricardo: opening_message')
      expect(described_class.current?(old)).to be(true)
    end
  end

  describe 'ciclo' do
    let(:cycle) { SocialSelling::Cycle.new(setting.reload) }

    it 'sem modelo, a abertura não sai e a pessoa continua na fila' do
      allow(llm).to receive(:chat).and_raise(SocialSelling::Llm::Error, 'processor_indisponivel')
      contact, ci = ig_contact('la_variedades7313')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      p = prospect(contact: contact, conversation: conv, last_incoming_at: noon - 1.hour)
      allow(SocialSelling::ExistingConversation).to receive(:source).and_return(nil)
      res = cycle.open!(p)
      expect(res['action']).to eq('sem_mensagem')
      expect(p.reload).to have_attributes(status: 'triado', approached_at: nil)
      expect(conv.messages.outgoing.count).to eq(0)
    end

    it 'abertura de versão antiga é refeita antes do envio' do
      allow(SocialSelling::ExistingConversation).to receive(:source).and_return(nil)
      allow(llm).to receive(:chat).and_return({ 'tipo_perfil' => 'marca_loja', 'nome_pessoa' => '',
                                                'observacao' => 'variedade de produtos, incluindo semijoias', 'mensagem' => la_message })
      contact, ci = ig_contact('la_variedades7313')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 1.hour)
      p = prospect(contact: contact, conversation: conv, last_incoming_at: noon - 1.hour,
                   opening_message: "Oi, La!\n\nAqui é da Incon.\n\nHoje você trabalha com revendedoras?")
      cycle.open!(p)
      expect(conv.messages.outgoing.last.content).to eq(la_message)
    end

    it 'conversa já ativa nunca recebe abertura (nem gera texto)' do
      contact, ci = ig_contact('la_variedades7313')
      conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
      conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 1.hour)
      p = prospect(contact: contact, conversation: conv, last_incoming_at: noon - 1.hour)
      expect(llm).not_to receive(:chat)
      res = cycle.open!(p)
      expect(res['action']).to eq(SocialSelling::ExistingConversation::STATUS)
      expect(conv.messages.outgoing.count).to eq(0)
    end

    describe 'follow-up' do
      let(:contact_conv) do
        contact, ci = ig_contact('la_variedades7313')
        conv = Conversation.create!(inbox: box, contact: contact, contact_inbox: ci, status: :open)
        conv.messages.create!(inbox: box, message_type: :incoming, content: 'Oi', sender: contact, created_at: noon - 20.hours)
        conv.messages.create!(inbox: box, message_type: :outgoing, content: la_message, sender: user, created_at: noon - 19.hours)
        [contact, conv]
      end

      def waiting(contact, conv, attrs = {})
        prospect({ status: 'abordado', approached_at: noon - 19.hours, last_outgoing_at: noon - 19.hours,
                   last_incoming_at: noon - 20.hours, conversation: conv, contact: contact, opening_channel: 'api',
                   opening_message: la_message }.merge(attrs))
      end

      it 'é escrito pelo modelo com o histórico e a direção do número' do
        contact, conv = contact_conv
        p = waiting(contact, conv)
        followup = "Passando de novo por aqui, porque a Incon ajuda marcas a organizar a venda com revendedoras.\n\n" \
                   'Hoje vocês vendem só direto ou já pensaram em ter revendedoras?'
        expect(llm).to receive(:chat) do |messages, **|
          expect(messages.last[:content]).to include('Achei legal que vocês trabalham').and include('Follow-up número 1')
          expect(messages.last[:content]).to include('Retomando por aqui')
          { 'mensagem' => followup }
        end
        res = SocialSelling::Cycle.new(setting.reload).step
        expect(res['action']).to eq('followup')
        expect(p.reload.followups_sent).to eq(1)
        expect(conv.messages.outgoing.last.content).to eq(followup)
      end

      it 'sem modelo nada sai; depois de 3 falhas desiste daquele follow-up' do
        contact, conv = contact_conv
        p = waiting(contact, conv)
        allow(llm).to receive(:chat).and_raise(SocialSelling::Llm::Error, 'processor_indisponivel')
        3.times do
          setting.reload.update_columns(next_send_at: nil)
          expect(SocialSelling::Cycle.new(setting.reload).step['action']).to eq('sem_mensagem')
        end
        expect(SocialSelling::Cycle.new(setting.reload).step['action']).not_to eq('sem_mensagem')
        expect(p.reload.followups_sent).to eq(0)
        expect(conv.messages.outgoing.count).to eq(1)
      end

      it 'quem respondeu não recebe follow-up' do
        contact, conv = contact_conv
        p = waiting(contact, conv, last_incoming_at: noon - 1.hour)
        expect(llm).not_to receive(:chat)
        expect(SocialSelling::Cycle.new(setting.reload).followup!(p, 1)['action']).to eq('respondeu')
        expect(conv.messages.outgoing.count).to eq(1)
      end

      it 'validador: não pergunta de novo se trabalha com revendedoras a quem já recruta' do
        text = "Retomando por aqui.\n\nHoje vocês já trabalham com revendedoras ou ainda estão estruturando isso?"
        expect(SocialSelling::FollowupWriter.invalid_reason(text, number: 1, classe: 'vende_com_revendedoras')).to eq('pergunta_ja_respondida')
        expect(SocialSelling::FollowupWriter.invalid_reason(text, number: 1, classe: 'vende_sem_revenda')).to be_nil
      end

      it 'validador: recusa repetir a abertura e exige WhatsApp no último' do
        history = "[10/12 12:00] Incon: #{la_message.squish}"
        rep = "Retomando.\n\nHoje o pedido é diretamente com vocês ou vocês também trabalham com revendedor?"
        expect(SocialSelling::FollowupWriter.invalid_reason(rep, number: 1, history: history)).to eq('repetiu_mensagem')
        expect(SocialSelling::FollowupWriter.invalid_reason("Última mensagem por aqui.\n\nSe fizer sentido, me chama.",
                                                            number: 3)).to eq('sem_whatsapp')
        expect(SocialSelling::FollowupWriter.invalid_reason("Última mensagem por aqui.\n\nMe passa seu WhatsApp com DDD?", number: 3)).to be_nil
      end
    end
  end
end
