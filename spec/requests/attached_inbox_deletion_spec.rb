# frozen_string_literal: true

require 'rails_helper'

# The attached inbox is preserved by the channel: asking to delete it must not
# remove its conversations on the way to that refusal.
RSpec.describe Api::V1::InboxesController, type: :controller do
  include ActiveJob::TestHelper

  let(:user) { User.create!(email: 'inbox-deletion@example.com', name: 'Administrator') }
  let(:channel) do
    Channel::Whatsapp.create!(provider: 'evolution', phone_number: '+15550000001',
                              provider_config: { instance_name: 'Attached', existing_instance_attached: true })
  end
  let(:inbox) { Inbox.create!(name: 'Attached', channel: channel) }
  let(:contact) { Contact.create!(name: 'Synthetic', phone_number: '+15550000002') }
  let(:conversation) do
    Conversation.create!(inbox: inbox, contact: contact,
                         contact_inbox: ContactInbox.create!(inbox: inbox, contact: contact, source_id: '15550000002'))
  end

  before do
    ActiveJob::Base.queue_adapter = :test
    allow_any_instance_of(Channel::Whatsapp).to receive(:validate_provider_config)
    allow(controller).to receive(:authenticate_request!) do
      Current.user = user
      Current.service_authenticated = true
    end
    Message.create!(inbox: inbox, conversation: conversation, message_type: 'incoming', content: 'Synthetic', source: 'imported')
  end

  after { Current.reset }

  it 'refuses the request before queuing any cleanup' do
    delete :destroy, params: { id: inbox.id }, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(enqueued_jobs.pluck(:job)).not_to include(DeleteObjectJob)
  end

  it 'keeps conversations and messages when a cleanup job runs for it anyway' do
    DeleteObjectJob.perform_now(inbox)

    expect(inbox.reload.conversations.count).to eq(1)
    expect(inbox.messages.count).to eq(1)
  end
end
