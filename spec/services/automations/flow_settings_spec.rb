# frozen_string_literal: true

require 'rails_helper'

# Plan 5 (Incon): free text, images, registration data, webhook, reminders, invalid replies, attendant
# requests and "new click restarts". Inbox outside the CRA: the generic ad rule applies.
RSpec.describe 'Automation flow settings' do # rubocop:disable RSpec/DescribeClass
  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000009',
      provider_config: { 'instance_name' => 'incon-like', 'existing_instance_attached' => true,
                         'attachment_state' => 'active', 'attached_instance_id' => 'not-the-cra' }
    )
  end
  let(:inbox) { Inbox.create!(name: 'Generic WA', channel: channel, enable_auto_assignment: false) }
  let(:contact) { Contact.create!(name: 'Lead sintético', phone_number: '+5547999990001') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5547999990001') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox, created_at: 3.days.ago) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:settings) do
    { 'reminders' => [{ 'after_seconds' => 7200, 'text' => 'Oi! Vamos continuar?' },
                      { 'after_seconds' => 14_400, 'text' => 'Chegou por aí?' }],
      'invalid_reply_text' => 'Toque no botão, por favor.', 'invalid_max' => 3,
      'human_keywords' => ['atendente', 'falar com alguém'], 'human_reply_text' => 'Vou avisar o time.',
      'new_click_restarts' => true, 'idle_expiry' => true }
  end
  let(:automation) do
    Automation.create!(name: 'Incon', client: 'incon', inbox: inbox, trigger: { 'kind' => 'ad' },
                       typebot_public_id: 'incon-pub', status: 'active', activated_at: 1.day.ago,
                       expiry_seconds: 7.days.to_i, settings: settings,
                       actions: { 'cadastro' => [{ 'type' => 'webhook', 'url' => 'https://n8n.example.com/hook', 'token' => 'segredo' }] })
  end
  let(:typebot) { instance_double(Automations::Typebot::Client) }
  let(:adapter) { instance_double(Automations::Channels::Whatsapp) }

  before do
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
    allow(Automations::Typebot::Client).to receive(:new).and_return(typebot)
    allow(Automations::Channels::Whatsapp).to receive(:new).and_return(adapter)
    automation
  end

  def ad_message(clid: 'clid-1', at: Time.current)
    id = SecureRandom.hex
    conversation.messages.create!(
      inbox: inbox, content: 'Olá, vi o anúncio', message_type: :incoming, source: :imported, source_id: id,
      content_attributes: { 'lead_acquisition' => { 'source' => 'ctwa', 'ctwa_clid' => clid, 'provider_message_id' => id,
                                                     'ad_source_id' => '120001', 'ad_source_url' => 'https://www.instagram.com/p/x',
                                                     'occurred_at' => at.iso8601(6) } }
    )
  end

  def incoming(content)
    conversation.messages.create!(inbox: inbox, content: content, message_type: :incoming, source: :imported, source_id: SecureRandom.hex)
  end

  def observe(message, selection: nil)
    Automations::Gatekeeper.observe(message, selection: selection)
  end

  def step(items:, input_kind:, options: nil, commands: [], session_id: 'tb-1', input_id: nil)
    texts = items.select { |i| i['kind'] == 'text' }.map { |i| i['text'] }
    Automations::Typebot::Client::Step.new(session_id, texts, commands, options, input_kind && 'x', items, input_kind, input_id)
  end

  def text(value) = { 'kind' => 'text', 'text' => value }

  describe 'entry' do
    it 'generic_ad_entry_opens_a_session_in_an_old_conversation_when_new_click_restarts' do
      incoming('mensagem antiga')
      m = ad_message
      session = observe(m)
      expect(session).to be_a(AutomationSession)
      expect(session.automation).to eq(automation)
    end

    it 'a_message_without_ad_signal_never_opens' do
      automation
      expect(observe(incoming('Oi'))).to be_nil
      expect(AutomationSession.count).to eq(0)
    end

    it 'an_ad_signal_older_than_the_activation_never_opens' do
      automation
      expect(observe(ad_message(at: 2.days.ago))).to be_nil
    end

    it 'a_new_click_replaces_the_open_session' do
      first = observe(ad_message(clid: 'clid-1'))
      second = observe(ad_message(clid: 'clid-2'))
      expect(first.reload.result).to eq('replaced:new_click')
      expect(second).to be_a(AutomationSession)
      expect(second.id).not_to eq(first.id)
    end

    it 'the_same_click_keeps_the_open_session' do
      first = observe(ad_message(clid: 'clid-1'))
      observe(ad_message(clid: 'clid-1'))
      expect(first.reload.state).to eq('pending')
      expect(AutomationSession.count).to eq(1)
    end

    it 'a_new_click_after_a_human_took_over_does_not_reopen' do
      first = observe(ad_message(clid: 'clid-1'))
      first.update!(state: 'human', result: 'handoff:human_request')
      expect(observe(ad_message(clid: 'clid-2'))).to be_nil
    end

    it 'a_new_click_after_a_finished_session_reopens' do
      first = observe(ad_message(clid: 'clid-1'))
      first.update!(state: 'done', result: 'cadastro')
      expect(observe(ad_message(clid: 'clid-2'))).to be_a(AutomationSession)
    end
  end

  describe 'answers' do
    let!(:session) { observe(ad_message) }

    it 'a_typed_answer_to_a_text_question_goes_to_the_typebot' do
      session.update!(state: 'waiting', input_kind: 'text', options: [], prompt: 'Seu nome?')
      observe(incoming('  Maria Souza '))
      session.reload
      expect(session.state).to eq('pending')
      expect(session.answers.last).to eq('answer' => 'Maria Souza', 'sent' => false)
    end

    it 'typed_text_on_a_choice_gets_the_invalid_notice_and_gives_up_after_the_max' do
      session.update!(state: 'waiting', input_kind: 'choice', options: [{ 'id' => "aut-#{session.token}-0", 'title' => 'A' }])
      observe(incoming('não sei'))
      expect(session.reload.notice).to eq('invalid')
      session.reload.update!(state: 'waiting', notice: nil)
      observe(incoming('hein'))
      session.reload.update!(state: 'waiting', notice: nil)
      observe(incoming('???'))
      expect(session.reload.notice).to eq('give_up')
    end

    it 'an_attendant_keyword_records_the_human_request' do
      session.update!(state: 'waiting', input_kind: 'choice', options: [{ 'id' => 'x', 'title' => 'A' }])
      observe(incoming('Quero falar com ALGUÉM'))
      expect(session.reload.notice).to eq('human_request')
    end

    it 'an_answer_extends_the_expiry_with_idle_expiry' do
      session.update!(state: 'waiting', input_kind: 'text', options: [], expires_at: 1.hour.from_now)
      observe(incoming('Maria'))
      expect(session.reload.expires_at).to be > 6.days.from_now
    end

    it 'without_settings_typed_text_on_a_choice_keeps_the_old_wait_rule' do
      automation.update!(settings: {})
      session.update!(state: 'waiting', options: [{ 'id' => 'x', 'title' => 'A' }])
      observe(incoming('texto'))
      expect(session.reload.typed_at).to be_present
      expect(session.notice).to be_nil
    end
  end

  describe 'delivery' do
    let!(:session) { observe(ad_message) }

    it 'sends_images_with_the_following_text_as_caption_then_the_text_question' do
      allow(typebot).to receive(:start).and_return(
        step(items: [text('Oi!'), { 'kind' => 'image', 'url' => 'https://cdn.example.com/a.jpg' }, text('Legenda'), text('Seu nome?')],
             input_kind: 'text', options: [])
      )
      expect(adapter).to receive(:send_text).with('Oi!').ordered.and_return('m1')
      expect(adapter).to receive(:send_image).with('https://cdn.example.com/a.jpg', 'Legenda').ordered.and_return('m2')
      expect(adapter).to receive(:send_text).with('Seu nome?').ordered.and_return('m3')
      Automations::Delivery.new(session).call
      session.reload
      expect(session.state).to eq('waiting')
      expect(session.input_kind).to eq('text')
      expect(session.prompt).to eq('Seu nome?')
    end

    it 'keeps_the_original_question_when_the_typebot_repeats_the_input_with_its_error_message' do
      session.update!(typebot_session_id: 'tb-1', state: 'pending', answers: [{ 'answer' => 'xx', 'sent' => false }],
                      input_kind: 'text', input_id: 'in-email', prompt: 'O seu melhor e-mail?')
      allow(typebot).to receive(:continue).and_return(
        step(items: [text('Não consegui ler essa resposta. Digite um e-mail válido.')], input_kind: 'text', options: [], input_id: 'in-email')
      )
      allow(adapter).to receive(:send_text).and_return('m1')
      Automations::Delivery.new(session).call
      expect(session.reload.prompt).to eq('O seu melhor e-mail?')
    end

    it 'takes_the_new_question_when_the_input_changes' do
      session.update!(typebot_session_id: 'tb-1', state: 'pending', answers: [{ 'answer' => 'Maria', 'sent' => false }],
                      input_kind: 'text', input_id: 'in-nome', prompt: 'Seu nome?')
      allow(typebot).to receive(:continue).and_return(
        step(items: [text('O seu melhor e-mail?')], input_kind: 'text', options: [], input_id: 'in-email')
      )
      allow(adapter).to receive(:send_text).and_return('m1')
      Automations::Delivery.new(session).call
      session.reload
      expect(session.prompt).to eq('O seu melhor e-mail?')
      expect(session.input_id).to eq('in-email')
    end

    it 'weaves_the_conversational_question_into_the_reminder' do
      session.update!(state: 'waiting', input_kind: 'text', options: [], prompt: 'O seu melhor e-mail?',
                      reminder_question: 'qual é o seu melhor e-mail?', last_inbound_at: 3.hours.ago)
      automation.update!(settings: automation.settings.merge('reminders' => [{ 'after_seconds' => 60, 'text' => 'Passando aqui 🙂 só me responde aqui, {pergunta}' }]))
      expect(adapter).to receive(:send_text).with('Passando aqui 🙂 só me responde aqui, qual é o seu melhor e-mail?').and_return('m1')
      Automations::Delivery.new(session.reload).call
    end

    it 'without_a_conversational_form_the_question_follows_the_reminder_sentence' do
      session.update!(state: 'waiting', input_kind: 'text', options: [], prompt: 'O seu melhor e-mail?', last_inbound_at: 3.hours.ago)
      automation.update!(settings: automation.settings.merge('reminders' => [{ 'after_seconds' => 60, 'text' => 'Passando aqui 🙂 só me responde aqui, {pergunta}' }]))
      expect(adapter).to receive(:send_text).with("Passando aqui 🙂 só me responde aqui:\n\nO seu melhor e-mail?").and_return('m1')
      Automations::Delivery.new(session.reload).call
    end

    it 'stores_the_registration_data_and_posts_the_webhook_at_the_end' do
      session.update!(typebot_session_id: 'tb-1', answers: [{ 'answer' => 'Maria', 'sent' => false }])
      allow(typebot).to receive(:continue).and_return(
        step(items: [text('Obrigada!')], input_kind: nil,
             commands: [[:data, 'nome', 'Maria'], [:data, 'email', 'm@x.com'], [:result, 'cadastro']])
      )
      allow(adapter).to receive(:send_text).and_return('m9')
      request = nil
      allow(HTTParty).to receive(:post) { |url, opts| request = [url, opts]; instance_double(HTTParty::Response, code: 200) }
      Automations::Delivery.new(session).call
      session.reload
      expect(session.state).to eq('done')
      expect(session.data).to eq('nome' => 'Maria', 'email' => 'm@x.com')
      body = JSON.parse(request[1][:body])
      expect(request[0]).to eq('https://n8n.example.com/hook')
      expect(request[1][:headers]['X-Automation-Token']).to eq('segredo')
      expect(body).to include('session_id' => session.id, 'result' => 'cadastro', 'data' => { 'nome' => 'Maria', 'email' => 'm@x.com' })
      expect(body['contact']['phone']).to eq(contact.reload.phone_number.gsub(/\D/, '')) # receiver normalises the 9th digit
      expect(body['ad']).to include('ctwa_clid' => 'clid-1', 'source_id' => '120001', 'source_url' => 'https://www.instagram.com/p/x')
    end

    it 'a_webhook_5xx_keeps_the_session_in_move_and_retries' do
      session.update!(typebot_session_id: 'tb-1', answers: [{ 'answer' => 'x', 'sent' => false }])
      allow(typebot).to receive(:continue).and_return(step(items: [], input_kind: nil, commands: [[:result, 'cadastro']]))
      allow(HTTParty).to receive(:post).and_return(instance_double(HTTParty::Response, code: 502),
                                                   instance_double(HTTParty::Response, code: 200))
      Automations::Delivery.new(session).call
      expect(session.reload.state).to eq('move')
      Automations::Delivery.new(session).call
      expect(session.reload.state).to eq('done')
      expect(HTTParty).to have_received(:post).twice
    end

    it 'a_due_reminder_resends_the_question_with_its_text_once' do
      options = [{ 'id' => "aut-#{session.token}-0", 'title' => 'A' }]
      session.update!(state: 'waiting', input_kind: 'choice', options: options, prompt: 'Escolha:', last_inbound_at: 3.hours.ago)
      expect(adapter).to receive(:send_choice).with("Oi! Vamos continuar?\n\nEscolha:", options, session.token).once.and_return('r1')
      Automations::Delivery.new(session).call
      Automations::Delivery.new(session.reload).call
      expect(session.reload.reminders_sent).to eq(1)
      expect(session.state).to eq('waiting')
    end

    it 'the_invalid_notice_sends_the_text_and_the_question_again' do
      session.update!(state: 'pending', notice: 'invalid', input_kind: 'choice', prompt: 'Escolha:',
                      options: [{ 'id' => 'aut-t-0', 'title' => 'A' }])
      expect(adapter).to receive(:send_choice).with("Toque no botão, por favor.\n\nEscolha:", anything, anything).and_return('n1')
      Automations::Delivery.new(session).call
      expect(session.reload.state).to eq('waiting')
      expect(session.notice).to be_nil
    end

    it 'a_human_request_sends_the_reply_and_ends_with_a_person' do
      session.update!(state: 'pending', notice: 'human_request')
      expect(adapter).to receive(:send_text).with('Vou avisar o time.').and_return('h1')
      Automations::Delivery.new(session).call
      expect(session.reload.state).to eq('human')
      expect(session.result).to eq('handoff:human_request')
    end

    it 'prefills_typebot_variables_from_earlier_sessions_of_the_contact' do
      AutomationSession.create!(conversation: conversation, automation: automation, state: 'done', token: 'x',
                                expires_at: 1.day.ago, data: { 'nome' => 'Maria' })
      expect(typebot).to receive(:start).with('incon-pub', { 'nome' => 'Maria' })
                                        .and_return(step(items: [text('Oi Maria')], input_kind: 'text', options: []))
      allow(adapter).to receive(:send_text).and_return('p1')
      Automations::Delivery.new(session).call
    end
  end

  describe 'settings validation' do
    it 'refuses_unknown_keys_and_decreasing_reminders' do
      automation.settings = { 'nope' => 1 }
      expect(automation).not_to be_valid
      automation.settings = { 'reminders' => [{ 'after_seconds' => 600, 'text' => 'a' }, { 'after_seconds' => 300, 'text' => 'b' }] }
      expect(automation).not_to be_valid
    end

    it 'refuses_a_webhook_without_https' do
      automation.actions = { 'cadastro' => [{ 'type' => 'webhook', 'url' => 'http://inseguro' }] }
      expect { automation.activate! }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end
end
