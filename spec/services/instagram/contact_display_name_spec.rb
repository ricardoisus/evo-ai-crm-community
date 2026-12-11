# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Instagram::ContactDisplayName do
  describe '.from_profile' do
    it 'prefers the profile name' do
      expect(described_class.from_profile('name' => 'Maria Souza', 'username' => 'maria')).to eq('Maria Souza')
    end

    it 'falls back to the @username when there is no name' do
      expect(described_class.from_profile('username' => 'maria.joias')).to eq('@maria.joias')
      expect(described_class.from_profile('name' => ' ', 'username' => '@maria')).to eq('@maria')
    end

    it 'returns nil without name or username' do
      expect(described_class.from_profile('id' => '1')).to be_nil
      expect(described_class.from_profile(nil)).to be_nil
    end
  end

  describe '.placeholder?' do
    it 'detects blank, Haikunator and numeric id names' do
      expect(described_class.placeholder?(nil)).to be(true)
      expect(described_class.placeholder?('shrill-sun-4821')).to be(true)
      expect(described_class.placeholder?('17841412488365232')).to be(true)
      expect(described_class.placeholder?('123', source_id: '123')).to be(true)
    end

    it 'keeps real names' do
      expect(described_class.placeholder?('Maria Souza')).to be(false)
      expect(described_class.placeholder?('@maria')).to be(false)
    end
  end

  describe '.apply' do
    let(:contact) { instance_double(Contact, name: 'shrill-sun-4821') }

    it 'replaces a placeholder name' do
      expect(contact).to receive(:update!).with(name: '@maria')
      described_class.apply(contact, { 'username' => 'maria' })
    end

    it 'never overwrites a name edited by the team' do
      allow(contact).to receive(:name).and_return('Maria (cliente VIP)')
      expect(contact).not_to receive(:update!)
      described_class.apply(contact, { 'name' => 'Maria Souza' })
    end
  end
end
