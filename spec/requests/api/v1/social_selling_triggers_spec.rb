# frozen_string_literal: true

require 'rails_helper'

# Comment and Story triggers must be configurable from the Social Selling screen.
RSpec.describe 'Social Selling trigger settings API', type: :request do
  let(:user) { User.create!(name: 'Admin', email: "ss-#{SecureRandom.hex(4)}@example.com") }
  let(:inbox) do
    channel = Channel::Instagram.new(instagram_id: SecureRandom.hex(6), access_token: 't', expires_at: 1.day.from_now)
    channel.save!(validate: false)
    Inbox.create!(name: 'ig', channel: channel, enable_auto_assignment: false)
  end
  let(:path) { "/api/v1/social_selling/#{inbox.id}" }
  let(:setting) { SocialSellingSetting.create!(inbox: inbox, config: { 'pipeline_id' => 'keep-me' }) }

  before do
    allow_any_instance_of(Channel::Instagram).to receive(:subscribe)
    current = user
    allow_any_instance_of(Api::BaseController).to receive(:authenticate_request!) do
      Current.user = current
      Current.service_authenticated = true
      Current.authentication_method = 'service_token'
    end
    allow(user).to receive(:administrator?).and_return(true)
    setting
  end

  after { Current.reset }

  def save(settings)
    patch path, params: { settings: settings }, as: :json
  end

  it 'saves the comment and story trigger settings without touching other keys' do
    save(comment_trigger_enabled: true, story_trigger_enabled: true, comment_keywords: [' venda ', 'vendas', ''],
         comment_public_reply_enabled: false, comment_public_replies: ['Olha o Direct'], comment_private_reply: 'Oi{nome}!',
         comment_button_title: 'Liberar', diagnostic_reminder_hours: 3.5, diagnostic_reminder_text: 'Faltou pouco',
         comment_only_usernames: ['@Teste.Conta'])

    expect(response).to have_http_status(:ok)
    expect(setting.reload.config).to include(
      'comment_trigger_enabled' => true, 'story_trigger_enabled' => true, 'comment_keywords' => %w[venda vendas],
      'comment_public_reply_enabled' => false, 'comment_public_replies' => ['Olha o Direct'],
      'comment_private_reply' => 'Oi{nome}!', 'comment_button_title' => 'Liberar', 'diagnostic_reminder_hours' => 3.5,
      'diagnostic_reminder_text' => 'Faltou pouco', 'comment_only_usernames' => ['teste.conta'], 'pipeline_id' => 'keep-me'
    )
    expect(JSON.parse(response.body).dig('data', 'settings', 'comment_keywords')).to eq(%w[venda vendas])
  end

  it 'refuses an invalid button title' do
    save(comment_button_title: 'x' * 21)
    expect(response.status).to be >= 400
    expect(setting.reload.config).not_to have_key('comment_button_title')
  end

  it 'refuses an empty keyword list' do
    save(comment_keywords: [])
    expect(response.status).to be >= 400
    expect(setting.reload.config).not_to have_key('comment_keywords')
  end

  it 'lets the test account list be cleared' do
    setting.update!(config: setting.config.merge('comment_only_usernames' => ['a']))
    save(comment_only_usernames: [])
    expect(setting.reload.config['comment_only_usernames']).to eq([])
  end
end
