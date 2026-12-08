module Automations
  # Interactive-message limits per channel. title_max applies to buttons (<= button_max
  # options); list_title_max applies to lists / carousels with more options than that.
  module ChannelLimits
    LIMITS = {
      'Channel::Whatsapp' => { choice_max: 10, button_max: 3, title_max: 20, list_title_max: 24 },
      'Channel::Instagram' => { choice_max: 30, button_max: 3, title_max: 20, list_title_max: 20 }
    }.freeze

    def self.for(inbox)
      LIMITS.fetch(inbox.channel_type) { raise UnsupportedChannel, "unsupported channel: #{inbox.channel_type}" }.dup
    end

    def self.title_max_for(limits, count)
      count > limits[:button_max] ? limits[:list_title_max] : limits[:title_max]
    end
  end
end
