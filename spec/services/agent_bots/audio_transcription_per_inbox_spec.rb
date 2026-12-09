require 'rails_helper'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true)

RSpec.describe 'Transcrição de áudio por canal (chave do agente)' do
  include ActiveJob::TestHelper

  let(:agent_id) { SecureRandom.uuid }
  let(:outgoing_url) { "http://evo_processor:8000/api/v1/a2a/#{agent_id}" }
  let(:transcribe_url) { "#{outgoing_url}/vetorial/transcribe" }
  let(:box) { Inbox.create!(name: 'Canal com IA', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:other_box) { Inbox.create!(name: 'Canal sem IA', channel: Channel::Api.create!, enable_auto_assignment: false) }
  let(:bot) do
    AgentBot.create!(name: 'Agente Incon', outgoing_url: outgoing_url, bot_provider: 'evo_ai', api_key: 'bot-key')
  end
  let(:contact) { Contact.create!(name: 'Lead sintético') }
  let(:listener) { AgentBotListener.instance }

  before do
    ActiveJob::Base.queue_adapter = :test
    allow(ActionCableListener.instance).to receive(:message_created)
    allow(ActionCableListener.instance).to receive(:message_updated)
    allow(BotRuntime::Config).to receive(:enabled?).and_return(true)
  end

  def link(inbox, enabled:)
    AgentBotInbox.create!(inbox: inbox, agent_bot: bot, status: :active, allowed_conversation_statuses: %w[open pending],
                          audio_transcription_enabled: enabled)
  end

  def conversation_for(inbox)
    ci = ContactInbox.create!(inbox: inbox, contact: contact, source_id: SecureRandom.hex(6))
    Conversation.create!(inbox: inbox, contact: contact, contact_inbox: ci, status: :open)
  end

  def audio_message(inbox, content: nil)
    message = conversation_for(inbox).messages.create!(inbox: inbox, sender: contact, message_type: :incoming, content: content)
    attachment = message.attachments.new(file_type: :audio, extension: 'mp4')
    attachment.file.attach(io: StringIO.new('fake-audio'), filename: 'audio.mp4', content_type: 'audio/mp4')
    attachment.save!
    message.reload
  end

  def event_for(message)
    Events::Base.new('message.created', Time.zone.now, message: message)
  end

  describe AgentBotInbox do
    it 'só fica ativa com a opção ligada, vínculo ativo e agente nativo' do
      link_on = link(box, enabled: true)
      expect(link_on.audio_transcription_active?).to be true

      link_on.update!(status: :inactive)
      expect(link_on.audio_transcription_active?).to be false

      link_off = link(other_box, enabled: false)
      expect(link_off.audio_transcription_active?).to be false

      webhook_bot = AgentBot.create!(name: 'Webhook', outgoing_url: 'http://x.invalid', bot_provider: 'webhook')
      link_off.update!(agent_bot: webhook_bot, audio_transcription_enabled: true)
      expect(link_off.audio_transcription_active?).to be false
    end
  end

  describe 'listener' do
    it 'canal com a opção ligada: transcreve antes de entregar ao agente' do
      link(box, enabled: true)
      message = audio_message(box)
      clear_enqueued_jobs

      listener.message_created(event_for(message))

      expect(AgentBots::TranscribeAudioAndDispatchJob).to have_been_enqueued.with(bot.id, message.id, 'message_created')
      expect(BotRuntime::SendEventJob).not_to have_been_enqueued
    end

    it 'canal sem a opção: segue como antes, sem transcrição nem chamada ao processor' do
      link(other_box, enabled: false)
      message = audio_message(other_box)
      clear_enqueued_jobs

      listener.message_created(event_for(message))

      expect(AgentBots::TranscribeAudioAndDispatchJob).not_to have_been_enqueued
      expect(BotRuntime::SendEventJob).to have_been_enqueued
      expect(WebMock).not_to have_requested(:post, /vetorial\/transcribe/)
    end

    it 'texto comum no canal ligado não passa pela transcrição' do
      link(box, enabled: true)
      message = conversation_for(box).messages.create!(inbox: box, sender: contact, message_type: :incoming, content: 'Oi')
      clear_enqueued_jobs

      listener.message_created(event_for(message))

      expect(AgentBots::TranscribeAudioAndDispatchJob).not_to have_been_enqueued
      expect(BotRuntime::SendEventJob).to have_been_enqueued
    end

    it 'message_updated não transcreve de novo' do
      link(box, enabled: true)
      message = audio_message(box)
      clear_enqueued_jobs

      listener.message_updated(Events::Base.new('message.updated', Time.zone.now, message: message))

      expect(AgentBots::TranscribeAudioAndDispatchJob).not_to have_been_enqueued
    end
  end

  describe AgentBots::TranscribeAudioAndDispatchJob do
    it 'transcreve com a chave do agente, grava na mídia e entrega o texto ao agente' do
      link(box, enabled: true)
      message = audio_message(box)
      stub = stub_request(:post, transcribe_url)
             .with(headers: { 'X-API-Key' => 'bot-key' })
             .to_return(status: 200, body: { text: 'Eu trabalho com consignação de semijoia.' }.to_json)
      clear_enqueued_jobs

      described_class.perform_now(bot.id, message.id, 'message_created')

      expect(stub).to have_been_requested.once
      expect(message.attachments.first.reload.meta['transcribed_text']).to eq('Eu trabalho com consignação de semijoia.')
      expect(BotRuntime::SendEventJob).to have_been_enqueued.with(
        hash_including(message_content: '[Áudio transcrito] Eu trabalho com consignação de semijoia.')
      )
    end

    it 'falha do processor: entrega como antes, sem erro' do
      link(box, enabled: true)
      message = audio_message(box, content: 'segue áudio')
      stub_request(:post, transcribe_url).to_return(status: 422, body: { error: 'agent_without_api_key' }.to_json)
      clear_enqueued_jobs

      expect { described_class.perform_now(bot.id, message.id, 'message_created') }.not_to raise_error

      expect(message.attachments.first.reload.meta).not_to have_key('transcribed_text')
      expect(BotRuntime::SendEventJob).to have_been_enqueued.with(hash_including(message_content: 'segue áudio'))
    end

    it 'reaproveita transcrição existente sem chamar o processor de novo' do
      link(box, enabled: true)
      message = audio_message(box, content: 'oi')
      message.attachments.first.update!(meta: { 'transcribed_text' => 'já transcrito' })
      clear_enqueued_jobs

      described_class.perform_now(bot.id, message.id, 'message_created')

      expect(WebMock).not_to have_requested(:post, transcribe_url)
      expect(BotRuntime::SendEventJob).to have_been_enqueued.with(
        hash_including(message_content: "oi\n\n[Áudio transcrito] já transcrito")
      )
    end
  end
end
