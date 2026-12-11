# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Instagram::FetchContactAvatarJob do
  let(:avatar) { instance_double(ActiveStorage::Attached::One, attached?: false) }
  let(:contact) { instance_double(Contact, avatar: avatar, name: 'Maria Souza', additional_attributes: {}) }
  let(:inbox) { instance_double(Inbox, instagram?: true) }
  let(:contact_inbox) do
    instance_double(ContactInbox, id: 'contact-inbox-1', source_id: 'ig-user-1', inbox: inbox, contact: contact)
  end
  let(:fetcher) { instance_double(Instagram::ContactProfileFetcher) }
  let(:contact_inbox_scope) { instance_double(ActiveRecord::Relation) }
  let(:response) do
    instance_double(
      HTTParty::Response,
      success?: true,
      code: 200,
      body: { profile_pic: 'https://cdn.example/avatar.jpg' }.to_json
    )
  end

  before do
    allow(ContactInbox).to receive(:includes).with(:inbox, contact: :avatar_attachment).and_return(contact_inbox_scope)
    allow(contact_inbox_scope).to receive(:find_by).with(id: 'contact-inbox-1').and_return(contact_inbox)
    allow(Instagram::ContactProfileFetcher).to receive(:new).with(inbox: inbox).and_return(fetcher)
    allow(fetcher).to receive(:call).with('ig-user-1').and_return(response)
  end

  it 'enqueues the safe avatar downloader when Instagram returns profile_pic' do
    expect(Avatar::AvatarFromUrlJob).to receive(:perform_later)
      .with(contact, 'https://cdn.example/avatar.jpg')

    described_class.new.perform('contact-inbox-1')
  end

  it 'does not call Instagram when the contact already has an avatar' do
    allow(avatar).to receive(:attached?).and_return(true)

    expect(fetcher).not_to receive(:call)
    expect(Avatar::AvatarFromUrlJob).not_to receive(:perform_later)

    described_class.new.perform('contact-inbox-1')
  end

  context 'when the contact only has a placeholder name' do
    let(:response) do
      instance_double(
        HTTParty::Response,
        success?: true,
        code: 200,
        body: { username: 'maria.joias', profile_pic: 'https://cdn.example/avatar.jpg' }.to_json
      )
    end

    before do
      allow(contact).to receive(:name).and_return('shrill-sun-4821')
      allow(contact).to receive(:update!)
    end

    it 'uses the @username as contact name and stores the handle even with an avatar' do
      allow(avatar).to receive(:attached?).and_return(true)

      expect(contact).to receive(:update!).with(name: '@maria.joias')
      expect(contact).to receive(:update!).with(
        additional_attributes: { 'social_profiles' => { 'instagram' => 'maria.joias' },
                                 'social_instagram_user_name' => 'maria.joias' }
      )
      expect(Avatar::AvatarFromUrlJob).not_to receive(:perform_later)

      described_class.new.perform('contact-inbox-1')
    end
  end

  context 'when the profile request fails' do
    let(:failure) { instance_double(HTTParty::Response, success?: false, code: 500) }
    let(:participants) { instance_double(Instagram::ParticipantUsernames) }

    before do
      allow(fetcher).to receive(:call).and_return(failure)
      allow(Rails.logger).to receive(:warn)
      allow(Instagram::ParticipantUsernames).to receive(:new).with(inbox: inbox).and_return(participants)
      allow(contact).to receive(:name).and_return('shrill-sun-4821')
    end

    it 'takes the @username from the conversation participants' do
      allow(participants).to receive(:call).and_return('ig-user-1' => 'maria.joias')

      expect(contact).to receive(:update!).with(name: '@maria.joias')
      expect(contact).to receive(:update!).with(hash_including(:additional_attributes))
      expect(Avatar::AvatarFromUrlJob).not_to receive(:perform_later)

      described_class.new.perform('contact-inbox-1')
    end

    it 'does nothing when the contact is not in any conversation' do
      allow(participants).to receive(:call).and_return({})

      expect(contact).not_to receive(:update!)

      described_class.new.perform('contact-inbox-1')
    end
  end
end
