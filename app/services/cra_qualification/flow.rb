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
          CraQualificationSession.create!(conversation: conversation, entry_message: message, step: 'profile',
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
      signal = message.content_attributes['lead_acquisition'] || {}
      message.incoming? && conversation.open? && conversation.assignee_id.nil? && conversation.created_at >= since &&
        signal['source'] == 'ctwa' && signal['tracking_click_verified'] == true &&
        signal['provider_message_id'] == message.source_id && Time.iso8601(signal.fetch('occurred_at')) >= since &&
        conversation.messages.where.not(id: message.id).all? { |prior| greeting?(prior) && prior.created_at >= 2.minutes.ago }
    rescue ArgumentError, KeyError
      false
    end

    def self.advance(session, message, selection)
      return if session.state.in?(%w[done human]) || message.source_id == session.provider_id

      return if session.step == 'profile' && session.entry_message && session.entry_message.created_at >= 2.minutes.ago && greeting?(message)

      if message.outgoing? || session.expires_at <= Time.current
        session.update!(state: 'human')
        return nil
      end
      return unless session.state.in?(%w[waiting inflight]) && selection&.start_with?("craq-#{session.token}-")

      answer = selection.split('-').last
      if session.step == 'profile' && Interaction::PROFILES.key?(answer)
        queue_step(session, Interaction::ELIGIBLE_PROFILES.include?(answer) ? 'diagnosis' : 'closing')
      elsif session.step == 'diagnosis' && Interaction::DIAGNOSES.key?(answer)
        queue_step(session, 'closing', qualified: answer != 'nenhum')
      end
    end

    def self.queue_step(session, step, qualified: false)
      session.update!(step: step, state: 'pending', token: SecureRandom.hex(12), qualified: qualified)
      session
    end
    private_class_method :eligible_entry?, :advance, :queue_step
  end
end
