require 'rails_helper'

RSpec.describe Automations::ChannelLimits do
  def inbox_of(type)
    instance_double(Inbox, channel_type: type)
  end

  it 'returns WhatsApp limits' do
    expect(described_class.for(inbox_of('Channel::Whatsapp')))
      .to eq(choice_max: 10, button_max: 3, title_max: 20, list_title_max: 24)
  end

  it 'returns Instagram limits' do
    expect(described_class.for(inbox_of('Channel::Instagram')))
      .to eq(choice_max: 30, button_max: 3, title_max: 20, list_title_max: 20)
  end

  it 'raises for unknown channels' do
    expect { described_class.for(inbox_of('Channel::Api')) }.to raise_error(Automations::UnsupportedChannel)
  end
end
