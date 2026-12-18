# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Automation AI takeover' do # rubocop:disable RSpec/DescribeClass
  let(:channel) do
    Channel::Whatsapp.create!(
      provider: 'evolution', phone_number: '+15550000009',
      provider_config: { 'instance_name' => 'ai-like', 'existing_instance_attached' => true,
                         'attachment_state' => 'active', 'attached_instance_id' => 'not-the-cra' }
    )
  end
  let(:inbox) { Inbox.create!(name: 'AI WA', channel: channel, enable_auto_assignment: false) }
  let(:contact_name) { 'maria das Dores' }
  let(:contact) { Contact.create!(name: contact_name, phone_number: '+5547999990001') }
  let(:contact_inbox) { ContactInbox.create!(inbox: inbox, contact: contact, source_id: '5547999990001') }
  let(:conversation) { Conversation.create!(inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:provider) { instance_double(Whatsapp::Providers::EvolutionService, sync_templates: nil) }
  let(:typebot) { instance_double(Automations::Typebot::Client) }
  let(:ai) { instance_double(Automations::Ai::Client) }
  let(:sent) { [] }
  let(:reminders) do
    [[120, 'Oi, {nome}! Pode responder por aqui. {pergunta}'], [1800, '{nome}, com uma resposta já sigo. {pergunta}'],
     [3600, 'Depende da sua situação. {pergunta}'], [7200, '{nome}, ainda quer saber? {pergunta}'],
     [28_800, '{nome}, vou encerrar por aqui.']].map { |after, text| { 'after_seconds' => after, 'text' => text } }
  end
  let(:settings) do
    { 'reminders' => reminders, 'ai_takeover' => { 'closing_text' => 'Um especialista vai assumir.' },
      'human_reply_text' => 'Certo! Um especialista vai continuar.' }
  end
  let(:automation) do
    Automation.create!(name: 'AI', client: 'ai', inbox: inbox, trigger: { 'kind' => 'ad' }, typebot_public_id: 'pub',
                       status: 'active', activated_at: 1.day.ago, settings: settings,
                       actions: { 'qualificado' => [{ 'type' => 'add_labels', 'labels' => ['qualificado'] }],
                                  'nao_qualificado' => [] })
  end

  def br(clock, day: 14) = ActiveSupport::TimeZone['America/Sao_Paulo'].parse("2026-12-#{day} #{clock}")

  before do
    travel_to(br('10:00'))
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow_any_instance_of(Channel::Whatsapp).to receive(:provider_service).and_return(provider)
    allow(Automations::Typebot::Client).to receive(:new).and_return(typebot)
    allow(Automations::Ai::Client).to receive(:new).and_return(ai)
    allow(ai).to receive(:first_name) { |name, **| name.split.first }
    allow(provider).to receive(:send_message) do |_number, message|
      sent << message.content
      SecureRandom.hex
    end
    allow(provider).to receive(:send_choice) do |_number, question, _options|
      sent << question
      SecureRandom.hex
    end
    allow(typebot).to receive(:start).and_return(step(['Boas-vindas', 'Qual a sua situação?'], options: %w[Militar Pensionista]))
    automation
  end

  def step(texts, options: nil, commands: [])
    Automations::Typebot::Client::Step.new('tb-1', texts, commands,
                                           options&.map { |o| { 'typebot_id' => o, 'title' => o } }, nil)
  end

  def incoming(content, **attrs)
    travel 1.second # the clock is frozen: keeps the order of the conversation
    conversation.messages.create!({ inbox: inbox, content: content, message_type: :incoming, source: :imported,
                                    source_id: SecureRandom.hex }.merge(attrs))
  end

  def audio
    travel 1.second
    message = conversation.messages.new(inbox: inbox, message_type: :incoming, source: :imported, source_id: SecureRandom.hex)
    message.attachments.new(file_type: :audio).file.attach(io: StringIO.new('ogg'), filename: 'a.ogg', content_type: 'audio/ogg')
    message.save!
    message
  end

  def observe(message, selection: nil)
    Automations::Gatekeeper.observe(message, selection: selection)
  end

  def say(content) = observe(incoming(content))

  def sweep = Automations::SweepJob.new.perform

  def open_session
    id = SecureRandom.hex
    observe(incoming('Olá, vi o anúncio', source_id: id, content_attributes: {
                       'lead_acquisition' => { 'ctwa_clid' => 'c1', 'provider_message_id' => id, 'occurred_at' => Time.current.iso8601(6) }
                     }))
    travel 1.second
    sweep
    sent.clear
    AutomationSession.last
  end

  def model(situacao: nil, doenca: nil, intent: 'answer', reply: 'Você tem alguma doença grave?')
    Automations::Ai::Reply.new(situacao: situacao, doenca: doenca, intent: intent, reply: reply)
  end

  # The job runs 15 s after the last message.
  def turn(session)
    travel 16.seconds
    Automations::Ai::Turn.new(AutomationSession.find(session.id)).call
  end

  def remind_at(time)
    travel_to(time)
    sweep
  end

  def notes = conversation.messages.where(private: true).pluck(:content)

  def team_writes(content = 'Oi, aqui é a Ana')
    conversation.messages.create!(inbox: inbox, content: content, message_type: :outgoing, source: :imported,
                                  source_id: SecureRandom.hex)
  end

  describe 'reminders' do
    it 'takes over 2 minutes later, as plain text with the name and the pending question' do
      session = open_session
      remind_at(br('10:01'))
      expect(sent).to be_empty
      remind_at(br('10:02:30'))
      expect(sent).to eq(['Oi, Maria! Pode responder por aqui. Hoje você é aposentado(a), pensionista de militar, militar ou ainda trabalha?'])
      expect(provider).to have_received(:send_choice).once # only the welcome question
      expect(session.reload).to have_attributes(state: 'waiting', reminders_sent: 1)
      expect(session.ai_since).to be_present
      expect(session.last_reminder_at).to be_present
    end

    context 'when the WhatsApp name is not clearly a first name' do
      let(:contact_name) { '+55 47 99999-0001' }

      it 'leaves the name out' do
        open_session
        remind_at(br('10:03'))
        remind_at(br('10:31'))
        expect(sent.first).to start_with('Oi! Pode responder')
        expect(sent.last).to start_with('Com uma resposta já sigo.')
      end
    end

    context 'when the WhatsApp name is not recognised as a person name' do
      let(:contact_name) { 'JCP' }

      it 'leaves the name out' do
        allow(ai).to receive(:first_name).with('JCP', model: nil).and_return(nil)
        open_session
        remind_at(br('10:03'))
        expect(sent.last).to start_with('Oi! Pode responder')
      end

      it 'leaves the name out when the check is unavailable' do
        allow(ai).to receive(:first_name).and_raise(Automations::Ai::Unavailable, 'status 500')
        open_session
        remind_at(br('10:03'))
        expect(sent.last).to start_with('Oi! Pode responder')
      end

      it 'never writes a name other than the one in the profile' do
        allow(ai).to receive(:first_name).and_return('Carlos')
        open_session
        remind_at(br('10:03'))
        expect(sent.last).to start_with('Oi! Pode responder')
      end
    end

    it 'reads the taps already made to ask only what is missing' do
      session = open_session
      allow(typebot).to receive(:continue).and_return(step(['Reserva ou reforma?'], options: %w[Reserva Reforma]))
      observe(incoming('Militar'), selection: "aut-#{session.token}-0")
      sweep
      expect(session.reload.ai_since).to be_nil
      sent.clear
      allow(ai).to receive(:turn).and_return(model(situacao: 'militar_inativo'))
      remind_at(br('10:05'))
      expect(sent).to eq(['Oi, Maria! Pode responder por aqui. Você está na reserva ou na reforma?'])
      expect(session.reload.ai_facts).to include('situacao' => 'militar_inativo')
    end

    it 'closes instead of asking again what was written before the buttons' do
      id = SecureRandom.hex
      session = observe(incoming('Olá', source_id: id, content_attributes: {
                                   'lead_acquisition' => { 'ctwa_clid' => 'c1', 'provider_message_id' => id,
                                                           'occurred_at' => Time.current.iso8601(6) }
                                 }))
      say('sou pensionista e tenho câncer com laudo')
      sweep
      sent.clear
      allow(ai).to receive(:turn).and_return(model(situacao: 'pensionista', doenca: 'com_documento'))
      expect { remind_at(br('10:05')) }.to have_enqueued_job(Automations::AiTurnJob)
      expect(sent).to be_empty
      turn(session)
      expect(sent).to eq(['Um especialista vai assumir.'])
      expect(session.reload).to have_attributes(state: 'done', result: 'qualificado')
    end

    it 'hands to the turn who refused before the buttons, only once' do
      id = SecureRandom.hex
      session = observe(incoming('Olá', source_id: id, content_attributes: {
                                   'lead_acquisition' => { 'ctwa_clid' => 'c1', 'provider_message_id' => id,
                                                           'occurred_at' => Time.current.iso8601(6) }
                                 }))
      say('não quero, obrigado')
      sweep
      sent.clear
      allow(ai).to receive(:turn).and_return(model(intent: 'not_interested'))
      remind_at(br('10:05'))
      turn(session)
      expect(sent).to be_empty
      expect(session.reload).to have_attributes(state: 'done', result: 'recusou')
    end

    it 'repeats the question of the buttons when the taps cannot be read' do
      session = open_session
      allow(typebot).to receive(:continue).and_return(step(['Reserva ou reforma?'], options: %w[Reserva Reforma]))
      observe(incoming('Militar'), selection: "aut-#{session.token}-0")
      sweep
      sent.clear
      allow(ai).to receive(:turn).and_raise(Automations::Ai::Unavailable, 'timeout')
      remind_at(br('10:05'))
      expect(sent).to eq(['Oi, Maria! Pode responder por aqui. Reserva ou reforma?'])
    end

    it 'sends one at a time after the night, keeping the intervals' do
      travel_to(br('23:00'))
      open_session
      remind_at(br('23:02:30'))
      expect(sent.size).to eq(1)
      remind_at(br('23:30'))
      remind_at(br('07:59', day: 15))
      expect(sent.size).to eq(1)
      remind_at(br('08:00', day: 15))
      sweep
      expect(sent.size).to eq(2)
      remind_at(br('08:29', day: 15))
      expect(sent.size).to eq(2)
      remind_at(br('08:30', day: 15))
      expect(sent.size).to eq(3)
      expect(sent.last).to start_with('Depende da sua situação.')
    end

    it 'says goodbye only once, however many times the person comes back' do
      session = open_session
      ['10:03', '10:31', '11:01', '12:02', '18:05'].each { |clock| remind_at(br(clock)) }
      expect(sent.last).to eq('Maria, vou encerrar por aqui.')
      expect(session.reload.state).to eq('waiting')

      travel_to(br('10:00', day: 16))
      say('voltei')
      allow(ai).to receive(:turn).and_return(model)
      turn(session)
      expect(sent.last).to eq('Você tem alguma doença grave?')
      sent.clear
      ['10:03', '10:31', '11:01', '12:02', '18:05', '23:00'].each { |clock| remind_at(br(clock, day: 16)) }
      expect(sent.size).to eq(4)
      expect(sent.join).not_to include('encerrar')
    end

    it 'does not repeat a send that was not confirmed' do
      session = open_session
      allow(provider).to receive(:send_message).and_return(nil)
      remind_at(br('10:03'))
      remind_at(br('10:04'))
      remind_at(br('10:40'))
      expect(provider).to have_received(:send_message).with(anything, have_attributes(content: a_string_starting_with('Oi'))).once
      expect(session.reload).to have_attributes(state: 'human', result: 'handoff:inflight_timeout')
    end

    it 'stops when the team wrote from the CRM screen' do
      session = open_session
      team_writes
      remind_at(br('10:03'))
      expect(sent).to be_empty
      expect(session.reload.state).to eq('human')
    end

    it 'stops when the conversation was assigned' do
      session = open_session
      conversation.update!(assignee: User.create!(email: 'ana@example.com', name: 'Ana'))
      remind_at(br('10:03'))
      expect(sent).to be_empty
      expect(session.reload.state).to eq('human')
    end

    it 'expires silently 7 days after the last message' do
      session = open_session
      expect(session.expires_at).to be_within(1.second).of(br('10:00') + 7.days)
      remind_at(br('10:01', day: 21))
      expect(sent).to be_empty
      expect(session.reload).to have_attributes(state: 'human', result: 'handoff:expired')
    end
  end

  describe 'typed and recorded answers' do
    it 'takes over at once and answers several messages a single time' do
      session = open_session
      say('oi')
      travel 5.seconds
      say('sou pensionista de militar')
      expect(session.reload).to have_attributes(state: 'pending', reminders_sent: 0)
      expect(session.ai_since).to be_present

      allow(ai).to receive(:turn).and_return(model(situacao: 'pensionista'))
      Automations::Ai::Turn.new(session.reload).call # still inside the 15 s
      expect(ai).not_to have_received(:turn)
      2.times { turn(session) }

      expect(ai).to have_received(:turn).once
      expect(ai).to have_received(:turn).with(hash_including(history: array_including(
        { 'role' => 'user', 'content' => 'oi' }, { 'role' => 'user', 'content' => 'sou pensionista de militar' }
      )))
      expect(sent).to eq(['Você tem alguma doença grave?'])
      expect(session.reload).to have_attributes(state: 'waiting')
      expect(session.ai_facts).to include('situacao' => 'pensionista')
      expect(session.expires_at).to be_within(2.minutes).of(Time.current + 7.days)
    end

    it 'schedules the turn 15 seconds after the message reaches the CRM' do
      session = open_session
      say('sou pensionista')
      expect { Automations::Delivery.after_ingress(session.reload) }.to have_enqueued_job(Automations::AiTurnJob).with(session.id)
    end

    it 'recovers a lost turn on the sweep' do
      session = open_session
      say('sou pensionista')
      travel 1.minute
      expect { sweep }.to have_enqueued_job(Automations::AiTurnJob).with(session.id)
    end

    it 'throws away the reply when a new message arrives while the model thinks' do
      session = open_session
      say('sou militar')
      allow(ai).to receive(:turn) do
        travel 1.second
        say('da reforma, desculpa')
        model
      end
      expect { turn(session) }.to have_enqueued_job(Automations::AiTurnJob)
      expect(sent).to be_empty
      expect(session.reload.state).to eq('pending')
    end

    it 'sends nothing when the team writes during the turn' do
      session = open_session
      say('sou pensionista')
      allow(ai).to receive(:turn) do
        observe(team_writes)
        model
      end
      turn(session)
      expect(sent).to be_empty
      expect(session.reload.state).to eq('human')
    end

    it 'keeps the buttons on arrival: a message before them does not take over' do
      id = SecureRandom.hex
      session = observe(incoming('Olá', source_id: id, content_attributes: {
                                   'lead_acquisition' => { 'ctwa_clid' => 'c1', 'provider_message_id' => id,
                                                           'occurred_at' => Time.current.iso8601(6) }
                                 }))
      say('quero saber')
      expect(session.reload.ai_since).to be_nil
      sweep
      expect(provider).to have_received(:send_choice).once
      expect(session.reload.state).to eq('waiting')
    end

    it 'takes over after the buttons when the message arrives while they are being sent' do
      id = SecureRandom.hex
      session = observe(incoming('Olá', source_id: id, content_attributes: {
                                   'lead_acquisition' => { 'ctwa_clid' => 'c1', 'provider_message_id' => id,
                                                           'occurred_at' => Time.current.iso8601(6) }
                                 }))
      allow(provider).to receive(:send_choice) do
        say('sou pensionista')
        'choice-id'
      end
      expect { sweep }.to have_enqueued_job(Automations::AiTurnJob)
      expect(session.reload).to have_attributes(state: 'pending')
      expect(session.ai_since).to be_present
    end

    it 'counts a tap on an old button as an answer once the AI took over' do
      session = open_session
      token = session.token
      remind_at(br('10:03'))
      observe(incoming('Militar'), selection: "aut-#{token}-0")
      expect(session.reload).to have_attributes(state: 'pending', answers: [])
      allow(ai).to receive(:turn).and_return(model(situacao: 'militar_inativo', reply: 'Reserva ou reforma?'))
      turn(session)
      expect(sent.last).to eq('Reserva ou reforma?')
      expect(typebot).not_to receive(:continue)
      sweep
    end

    it 'ignores a repeated tap before the AI took over' do
      session = open_session
      token = session.token
      allow(typebot).to receive(:continue).and_return(step(['Reserva ou reforma?'], options: %w[Reserva Reforma]))
      observe(incoming('Militar'), selection: "aut-#{token}-0")
      observe(incoming('Militar'), selection: "aut-#{token}-0")
      sweep
      observe(incoming('Militar'), selection: "aut-#{token}-0")
      expect(session.reload).to have_attributes(state: 'waiting', ai_since: nil, typed_at: nil)
    end

    it 'transcribes a recorded answer before reading it' do
      session = open_session
      message = audio
      observe(message)
      allow(ai).to receive(:transcribe).and_return('sou pensionista de militar')
      allow(ai).to receive(:turn).and_return(model(situacao: 'pensionista'))
      turn(session)
      expect(ai).to have_received(:turn).with(hash_including(history: array_including(
        { 'role' => 'user', 'content' => '[áudio] sou pensionista de militar' }
      )))
      expect(message.attachments.first.reload.meta['transcribed_text']).to eq('sou pensionista de militar')
    end

    it 'asks for text when the recording cannot be heard' do
      session = open_session
      observe(audio)
      allow(ai).to receive(:transcribe).and_return(nil)
      turn(session)
      expect(sent).to eq([Automations::Ai::Turn::UNHEARD_TEXT])
      expect(session.reload).to have_attributes(state: 'waiting', ai_unclear_count: 1)
    end
  end

  describe 'outcomes' do
    let!(:session) { open_session }

    def answer(reply, content = 'resposta')
      say(content)
      allow(ai).to receive(:turn).and_return(reply)
      turn(session)
      session.reload
    end

    it 'closes a complete qualification with the closing text, the actions and an internal note' do
      answer(model(situacao: 'pensionista', doenca: 'sem_documento'))
      expect(sent).to eq(['Um especialista vai assumir.'])
      expect(session).to have_attributes(state: 'done', result: 'qualificado')
      expect(conversation.reload.label_list).to include('qualificado')
      expect(notes).to eq(["Pré-qualificação feita pela IA\nSituação: pensionista de militar\n" \
                           "Saúde: doença grave sem documento\nResultado: qualificado"])
    end

    it 'closes a non qualified one with the same text' do
      answer(model(situacao: 'na_ativa', doenca: 'com_documento'))
      expect(sent).to eq(['Um especialista vai assumir.'])
      expect(session).to have_attributes(state: 'done', result: 'nao_qualificado')
    end

    it 'keeps what was already answered when the next reply only brings the rest' do
      answer(model(situacao: 'pensionista'))
      answer(model(doenca: 'com_documento'))
      expect(session.result).to eq('qualificado')
    end

    it 'waits for the card when it does not exist yet' do
      allow(Automations::Actions).to receive(:run).and_return(:pending)
      answer(model(situacao: 'pensionista', doenca: 'com_documento'))
      expect(session).to have_attributes(state: 'move', result: 'qualificado')
    end

    it 'passes to the team who asks for a person' do
      answer(model(intent: 'wants_human'))
      expect(sent).to eq(['Certo! Um especialista vai continuar.'])
      expect(session).to have_attributes(state: 'human', result: 'handoff:human_request')
      expect(notes.sole).to start_with('Pediu para falar com uma pessoa.')
    end

    it 'ends without reminders who does not want it' do
      answer(model(intent: 'not_interested'))
      expect(session).to have_attributes(state: 'done', result: 'recusou')
      remind_at(br('12:00'))
      expect(sent).to be_empty
    end

    it 'passes to the team after not understanding twice' do
      answer(model(intent: 'unclear', reply: 'Pode explicar?'))
      expect(session).to have_attributes(state: 'waiting', ai_unclear_count: 1)
      answer(model(intent: 'unclear'))
      expect(session).to have_attributes(state: 'human', result: 'handoff:invalid_limit')
      expect(sent).to eq(['Pode explicar?', 'Certo! Um especialista vai continuar.'])
    end

    it 'answers a question and goes back to the pending one' do
      answer(model(intent: 'question', reply: 'O especialista responde isso. Hoje você ainda trabalha?'))
      expect(sent).to eq(['O especialista responde isso. Hoje você ainda trabalha?'])
      expect(session.state).to eq('waiting')
    end

    it 'sends the fixed question instead of a reply outside the limits' do
      ['', 'a' * 501, 'Você recebe R$ 10 mil', 'São 20% do valor', 'Veja em www.exemplo.com', 'Veja em cradv.com.br'].each do |bad|
        sent.clear
        answer(model(reply: bad))
        expect(sent).to eq([Automations::Ai::Qualification::SITUACAO_QUESTION])
      end
    end

    it 'never sends a dash' do
      answer(model(reply: 'Entendi — você tem doença grave?'))
      expect(sent).to eq(['Entendi, você tem doença grave?'])
    end

    it 'hands over with a fixed message when the model is unavailable' do
      say('sou pensionista')
      allow(ai).to receive(:turn).and_raise(Automations::Ai::Unavailable, 'timeout')
      turn(session)
      expect(sent).to eq(['Um especialista do CR Advogados vai continuar o seu atendimento em breve.'])
      expect(session.reload).to have_attributes(state: 'human', result: 'handoff:ai_unavailable')
      expect(notes.sole).to include('IA indisponível')
    end

    it 'does not resend an unconfirmed reply and hands over' do
      allow(provider).to receive(:send_message).and_return(nil)
      answer(model)
      expect(session.state).to eq('inflight')
      travel 3.minutes
      sweep
      sweep
      expect(provider).to have_received(:send_message).with(anything, have_attributes(content: 'Você tem alguma doença grave?')).once
      expect(session.reload).to have_attributes(state: 'human', result: 'handoff:inflight_timeout')
    end

    it 'hands over a pending session when the takeover is switched off' do
      say('oi')
      automation.update!(settings: {})
      travel 1.minute
      sweep
      expect(session.reload).to have_attributes(state: 'human', result: 'handoff:ai_disabled')
      expect(sent).to be_empty
    end
  end

  describe 'sessions opened before the takeover was switched on' do
    it 'keep the old behaviour' do
      automation.update!(settings: {})
      session = open_session
      travel 1.minute
      automation.update!(settings: settings)
      remind_at(br('10:05'))
      expect(provider).to have_received(:send_choice).twice # reminder keeps the buttons
      say('quero falar')
      expect(session.reload).to have_attributes(state: 'waiting', ai_since: nil)
      expect(session.typed_at).to be_present
    end
  end

  describe 'agent reminders' do
    let(:settings) do
      { 'reminders' => reminders, 'human_reply_text' => 'Certo! Um especialista vai continuar.',
        'ai_takeover' => { 'closing_text' => 'Um especialista vai assumir.', 'agent_reminders' => true } }
    end
    let(:systems) { [] }

    def draft(text, send: true) = Automations::Ai::ReminderDraft.new(deliver: send, text: text)

    before do
      allow(ai).to receive(:reminder) do |system:, **|
        systems << system
        draft('Maria, militar reformado com doença grave pode ter isenção. Quer ver se você tem direito?')
      end
    end

    it 'sends what the agent wrote, with the step, the name and the question that is missing' do
      open_session
      remind_at(br('10:03'))
      expect(sent).to eq(['Maria, militar reformado com doença grave pode ter isenção. Quer ver se você tem direito?'])
      expect(systems.first).to include('ETAPA: 1 de 5', 'NOME: Maria', 'Hoje você é aposentado(a)')
    end

    it 'sends nothing when the agent chooses so, and moves on' do
      allow(ai).to receive(:reminder).and_return(draft('', send: false))
      session = open_session
      remind_at(br('10:03'))
      expect(sent).to be_empty
      expect(session.reload).to have_attributes(state: 'waiting', reminders_sent: 1)
    end

    it 'closes the sequence when the agent skips the goodbye' do
      calls = 0
      allow(ai).to receive(:reminder) { (calls += 1) < 5 ? draft('Quer ver se você tem direito?') : draft('', send: false) }
      session = open_session
      %w[10:03 10:31 11:02 12:03 18:05].each { |clock| remind_at(br(clock)) }
      expect(sent.size).to eq(4)
      expect(session.reload.ai_facts).to include('farewell_sent' => true)
      remind_at(br('18:30'))
      expect(sent.size).to eq(4)
    end

    it 'sends the configured text when the agent is unavailable' do
      allow(ai).to receive(:reminder).and_raise(Automations::Ai::Unavailable, 'status 500')
      open_session
      remind_at(br('10:03'))
      expect(sent).to eq(['Oi, Maria! Pode responder por aqui. Hoje você é aposentado(a), pensionista de militar, militar ou ainda trabalha?'])
    end

    it 'sends the configured text when the agent text is not safe' do
      ['Receba R$ 5 mil. Quer ver?', 'Veja em https://x.com agora', 'a' * 501].each do |bad|
        allow(ai).to receive(:reminder).and_return(draft(bad))
        session = open_session
        sent.clear
        remind_at(br('10:03'))
        expect(sent.first).to start_with('Oi, Maria!')
        session.update!(state: 'done')
        travel_to(br('10:00'))
        conversation.messages.destroy_all
      end
    end

    it 'does not send when the lead wrote while the agent was writing' do
      session = open_session
      allow(ai).to receive(:reminder) do
        say('espera')
        draft('Quer ver se você tem direito?')
      end
      remind_at(br('10:03'))
      expect(sent).to be_empty
      expect(session.reload.state).to eq('pending')
    end

    it 'leaves the name out of the prompt when the profile is not a person name' do
      allow(ai).to receive(:first_name).and_return(nil)
      open_session
      remind_at(br('10:03'))
      expect(systems.first).to include('NOME: nenhum')
    end
  end
end
