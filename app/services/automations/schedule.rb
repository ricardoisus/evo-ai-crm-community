# frozen_string_literal: true

module Automations
  # When each reminder of an AI takeover is due. Pure: no records, no clock.
  #
  # Times count from the lead's last message. The first one goes out at any hour (the lead just left); the
  # others wait for the end of the quiet hours and keep the configured interval between each other, so
  # what piled up overnight never goes out in a burst.
  module Schedule
    ZONE = 'America/Sao_Paulo'

    module_function

    # reminders: [[seconds, text], ...]; quiet: { 'start' => 21, 'end' => 8 } or nil.
    def due?(index:, reminders:, base:, last_reminder_at:, now:, quiet:) # rubocop:disable Metrics/ParameterLists
      after, = reminders[index]
      return false unless after
      return now >= base + after if index.zero?

      spacing = after - reminders[index - 1].first
      earliest = [base + after, last_reminder_at && (last_reminder_at + spacing)].compact.max
      now >= earliest && !quiet?(now, quiet)
    end

    def quiet?(time, quiet)
      return false unless quiet

      from = quiet['start'].to_i
      to = quiet['end'].to_i
      hour = time.in_time_zone(ZONE).hour
      from > to ? hour >= from || hour < to : hour >= from && hour < to
    end
  end
end
