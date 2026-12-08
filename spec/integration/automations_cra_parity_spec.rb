# frozen_string_literal: true

require 'rails_helper'

# Plan 4, Task 4: the 18 paths of the CRA triage (6 branches x 3 health answers) through Gatekeeper + Delivery,
# with a Typebot double that walks the same graph as the published bot "CRA · Triagem de anúncios".
RSpec.describe 'CRA triage as an automation: 18 paths' do
  HEALTH = ['Sim, com documento', 'Sim, sem documento', 'Sem diagnóstico'].freeze
  CLOSING = "A equipe de atendimento do CR Advogados vai entrar em contato com você em breve.\n\n" \
            'Enquanto isso, salve nosso contato para não perder nenhuma atualização importante sobre o seu atendimento.'
  PROFILE_OPTIONS = ['Militar inativo | Da reserva ou reformado', 'Pensionista de militar', 'Servidor público | Aposentado',
                     'Na ativa | Servidor público ou militar', 'Outra situação'].freeze
  # label, profile option, military status (or nil), qualifies?
  BRANCHES = [
    ['militar-reserva', PROFILE_OPTIONS[0], 'Na reserva', false], ['militar-reforma', PROFILE_OPTIONS[0], 'Na reforma', true],
    ['pensionista', PROFILE_OPTIONS[1], nil, true], ['aposentado', PROFILE_OPTIONS[2], nil, true],
    ['ativa', PROFILE_OPTIONS[3], nil, false], ['outra', PROFILE_OPTIONS[4], nil, false]
  ].freeze

  # Walks the published graph: which screen follows which answer.
  class TypebotDouble
    Step = Automations::Typebot::Client::Step

    def initialize
      @screens = {}
    end

    def start(_public_id)
      @screen = :profile
      render
    end

    def continue(_session_id, content)
      @screen = next_screen(content)
      render
    end

    private

    def next_screen(content)
      case @screen
      when :profile
        { PROFILE_OPTIONS[0] => :military, PROFILE_OPTIONS[1] => :health_q, PROFILE_OPTIONS[2] => :health_q }.fetch(content, :health_n)
      when :military then content == 'Na reforma' ? :health_q : :health_n
      when :health_q then content == 'Sem diagnóstico' ? :no : :yes
      when :health_n then :no
      end
    end

    def opts(*contents)
      contents.map.with_index do |content, i|
        title, description = content.split('|', 2).map(&:strip)
        { 'typebot_id' => "o#{i}", 'title' => title, 'description' => description.to_s, 'content' => content }
      end
    end

    def render
      case @screen
      when :profile then Step.new('tb-1', ['Olá! Seja bem-vindo(a)', 'Qual opção melhor representa sua situação hoje?'], [], opts(*PROFILE_OPTIONS), 'choice input')
      when :military then Step.new('tb-1', ['Você está na reserva ou na reforma?'], [], opts('Na reserva', 'Na reforma'), 'choice input')
      when :health_q, :health_n then Step.new('tb-1', ['Você possui alguma doença grave registrada em laudo ou relatório médico?'], [], opts(*HEALTH), 'choice input')
      when :yes then Step.new('tb-1', [CLOSING], [[:result, 'qualificado']], nil, nil)
      when :no then Step.new('tb-1', [CLOSING], [[:result, 'nao_qualificado']], nil, nil)
      end
    end
  end

  let(:instance_id) { LeadAutomations::CraAcquisition::INSTANCE_ID }
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000051',
                              provider_config: { 'instance_name' => 'Synthetic', 'existing_instance_attached' => true,
                                                 'attachment_state' => 'active', 'attached_instance_id' => instance_id,
                                                 'cra_qualification_entries_paused_at' => Time.current.iso8601 })
  end
  let(:inbox) { Inbox.create!(name: 'Synthetic CRA', channel: channel, enable_auto_assignment: false) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:actions) do
    { 'qualificado' => [{ 'type' => 'cra_qualified' }], 'nao_qualificado' => [], 'humano' => [{ 'type' => 'handoff_human' }] }
  end

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
    allow(Automations::Typebot::Client).to receive(:new).and_return(TypebotDouble.new)
    allow(provider).to receive(:send_message).and_return('txt-id')
    allow(provider).to receive(:send_choice).and_return('choice-id')
    allow(CraQualification::Qualifier).to receive(:call).and_return(:done)
    Automation.create!(name: 'CRA · Triagem de anúncios', client: 'cra', inbox: inbox, trigger: { 'kind' => 'ad' },
                       typebot_public_id: 'cra-triagem-anuncios', status: 'active', activated_at: 1.hour.ago, actions: actions)
  end

  def new_lead(index)
    contact = Contact.create!(name: "Synthetic #{index}", phone_number: "+55119999#{format('%05d', index)}")
    ci = ContactInbox.create!(inbox: inbox, contact: contact, source_id: "55119999#{format('%05d', index)}")
    conversation = Conversation.create!(inbox: inbox, contact: contact, contact_inbox: ci)
    signal = { 'source' => 'ctwa', 'tracking_click_verified' => true, 'provider_message_id' => "entry-#{index}",
               'inbox_id' => inbox.id, 'instance_id' => instance_id, 'occurred_at' => Time.current.iso8601 }
    entry = conversation.messages.create!(inbox: inbox, content: 'Quero saber mais', message_type: :incoming, source_id: "entry-#{index}",
                                          source: :imported, content_attributes: { 'lead_acquisition' => signal })
    [conversation, entry]
  end

  def tap(conversation, session, title)
    option = session.reload.options.find { |o| o['title'] == title }
    raise "option #{title.inspect} not offered: #{session.options.map { |o| o['title'] }}" unless option

    message = conversation.messages.create!(inbox: inbox, content: title, message_type: :incoming, source_id: SecureRandom.hex, source: :imported)
    Automations::Gatekeeper.observe(message, selection: option['id'])
    Automations::SweepJob.new.perform
  end

  index = 0
  BRANCHES.each do |label, profile, military, qualifies|
    HEALTH.each do |answer|
      index += 1
      expected = qualifies && answer != 'Sem diagnóstico'
      number = index

      it "path_#{number}_#{label}_#{answer.parameterize(separator: '_')}_#{expected ? 'qualifies' : 'does_not_qualify'}" do
        conversation, entry = new_lead(number)
        Automations::Gatekeeper.observe(entry, selection: nil)
        Automations::SweepJob.new.perform
        session = AutomationSession.find_by!(conversation: conversation)
        expect(session.state).to eq('waiting')

        tap(conversation, session, profile.split('|').first.strip)
        tap(conversation, session, military) if military
        tap(conversation, session, answer)

        session.reload
        expect(session.state).to eq('done')
        expect(session.result).to eq(expected ? 'qualificado' : 'nao_qualificado')
        expect(CraQualification::Qualifier).to have_received(:call).exactly(expected ? 1 : 0).times
        expect(provider).to have_received(:send_message).with(anything, satisfy { |m| m.content == CLOSING }).once
        expect(CraQualificationSession.exists?(conversation: conversation)).to be(false)
      end
    end
  end
end
