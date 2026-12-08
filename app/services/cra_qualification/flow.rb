# frozen_string_literal: true

module CraQualification
  class Flow
    def self.cra?(channel)
      channel.evolution_attached? &&
        channel.provider_config['attached_instance_id'] == LeadAutomations::CraAcquisition::INSTANCE_ID
    end

    def self.enabled_since(channel)
      return unless cra?(channel)

      Time.iso8601(channel.provider_config['cra_qualification_since'].to_s)
    rescue ArgumentError
      nil
    end

    PAUSE_KEY = 'cra_qualification_entries_paused_at'

    # New entries are paused while an automation replaces the fixed triage; open sessions keep running here.
    def self.entries_paused?(channel)
      cra?(channel) && channel.provider_config[PAUSE_KEY].present?
    end

    def self.pause_entries!(channel)
      write_pause(channel, Time.current.utc.iso8601)
    end

    def self.resume_entries!(channel)
      write_pause(channel, nil)
    end

    def self.write_pause(channel, value)
      config = channel.provider_config.to_h.dup
      value ? config[PAUSE_KEY] = value : config.delete(PAUSE_KEY)
      channel.update_column(:provider_config, config)
    end
    private_class_method :write_pause

    def self.observe(message, selection:)
      conversation = message.conversation
      since = enabled_since(conversation.inbox.channel)
      return unless since && since <= Time.current

      CraQualificationSession.transaction(requires_new: true) do
        conversation.lock!
        session = CraQualificationSession.find_by(conversation: conversation)
        if session
          advance(session, message, selection)
        elsif eligible_entry?(conversation, message, since)
          CraQualificationSession.create!(conversation: conversation, entry_message: message, step: 'welcome',
                                          state: 'pending', token: SecureRandom.hex(12), expires_at: 24.hours.from_now)
        end
      end
    rescue StandardError => e
      Rails.logger.warn("[CRA_QUALIFICATION] observation failed (#{e.class})")
    end

    def self.greeting?(message)
      return false unless message.outgoing? && message.whatsapp_observed? && message.content.present?

      channel = message.inbox.channel
      Array(channel.provider_config['cra_qualification_greeting_hashes']).include?(Digest::SHA256.hexdigest(message.content))
    end

    def self.eligible_entry?(conversation, message, since)
      conversation.open? && conversation.assignee_id.nil? && conversation.created_at >= since &&
        !entries_paused?(conversation.inbox.channel) &&
        !AutomationSession.exists?(conversation: conversation) && ad_entry_for?(message, since)
    end

    # Is this message the entry of an ad lead? The ad signal must belong to this very message, be newer than
    # `since`, and only recognised greetings (a block may supply the check) from the last 2 minutes may precede it.
    # Shared by the fixed triage and the `ad` trigger of automations, so both open on exactly the same entries.
    def self.ad_entry_for?(message, since, &greeting_check)
      greeting_check ||= method(:greeting?)
      signal = message.content_attributes['lead_acquisition'] || {}
      message.incoming? && ad_entry?(signal) && signal['provider_message_id'] == message.source_id &&
        Time.iso8601(signal.fetch('occurred_at')) >= since &&
        message.conversation.messages.where.not(id: message.id).all? { |prior| greeting_check.call(prior) && prior.created_at >= 2.minutes.ago }
    rescue ArgumentError, KeyError
      false
    end

    # WhatsApp sometimes omits the click ID, or the whole ad referral. The ad context
    # of the message still proves the origin.
    def self.ad_entry?(signal)
      (signal['source'] == 'ctwa' && signal['tracking_click_verified'] == true) || signal.values_at('tracking_ad_referral', 'tracking_ad_entry').include?(true)
    end

    def self.advance(session, message, selection)
      return if session.state.in?(%w[done human]) || message.source_id == session.provider_id

      return if session.step.in?(%w[welcome profile]) && session.entry_message && session.entry_message.created_at >= 2.minutes.ago && greeting?(message)

      if message.outgoing? || session.expires_at <= Time.current
        session.update!(state: 'human')
        return nil
      end
      return unless session.state.in?(%w[waiting inflight]) && selection&.start_with?("craq-#{session.token}-")

      answer = selection.split('-').last
      if session.step == 'profile' && Interaction::PROFILES.key?(answer)
        queue_step(session, step_after_profile(answer))
      elsif session.step == 'military_status' && Interaction::MILITARY_STATUSES.key?(answer)
        queue_step(session, answer == 'reforma' ? 'reform_diagnosis' : 'info_diagnosis')
      elsif session.step == 'info_diagnosis' && Interaction::DIAGNOSES.key?(answer)
        # Profiles outside the MQL criteria answer for the team and never qualify.
        queue_step(session, 'closing')
      elsif session.step.in?(%w[diagnosis reform_diagnosis]) && Interaction::DIAGNOSES.key?(answer)
        if session.step == 'diagnosis' && legacy_military_profile?(session)
          queue_step(session, 'military_status')
        else
          queue_step(session, 'closing', qualified: answer != 'nenhum')
        end
      end
    end

    def self.step_after_profile(answer)
      return 'military_status' if answer == 'militar'
      return 'diagnosis' if Interaction::DIRECT_DIAGNOSIS_PROFILES.include?(answer)

      'info_diagnosis'
    end

    def self.legacy_military_profile?(session)
      # Older sessions could already be waiting for a diagnosis after selecting Militar inativo.
      session.conversation.messages.incoming.where('created_at >= ?', session.created_at)
             .exists?(content: Interaction::PROFILES.fetch('militar'))
    end

    def self.queue_step(session, step, qualified: false)
      session.update!(step: step, state: 'pending', token: SecureRandom.hex(12), qualified: qualified)
      session
    end
    private_class_method :eligible_entry?, :advance, :step_after_profile, :legacy_military_profile?, :queue_step
  end
end
