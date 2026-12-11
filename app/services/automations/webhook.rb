# frozen_string_literal: true

module Automations
  # Action "webhook": posts the lead's registration (the Typebot `#crm dado` fields), the contact, the ad click and
  # the result to a URL set on the automation screen. The session id is the idempotency key.
  #
  # Outcome: :done on 2xx; :pending on a connection error, 429 or 5xx (the sweep tries again while the session lives);
  # :done on a timeout after sending (ambiguous: the receiver may have it, so it is never repeated); :human on 4xx.
  # Never logs the body: it carries lead data.
  class Webhook
    TIMEOUT = 15
    USER_AGENT = 'EvoCRM-Automations'

    def self.call(session, action, result, event: 'automation.finished', extra: {})
      new(session, action, result, event: event, extra: extra).call
    end

    def initialize(session, action, result, event: 'automation.finished', extra: {})
      @session = session
      @action = action
      @result = result
      @event = event
      @extra = extra
      @automation = session.automation
      @conversation = session.conversation
    end

    def call
      response = HTTParty.post(@action['url'], body: payload.to_json, headers: headers,
                                               timeout: TIMEOUT, open_timeout: TIMEOUT)
      outcome_for(response.code)
    rescue Net::ReadTimeout, Net::WriteTimeout
      Rails.logger.warn("[Automations::Webhook] ambiguous timeout session=#{@session.id}")
      :done
    rescue StandardError => e
      Rails.logger.warn("[Automations::Webhook] failed session=#{@session.id} error=#{e.class}")
      :pending
    end

    def payload
      {
        'event' => @event, 'session_id' => @session.id, 'result' => @result,
        'test' => @automation.status == 'test',
        'automation' => { 'id' => @automation.id, 'name' => @automation.name, 'client' => @automation.client },
        'inbox' => { 'id' => @conversation.inbox_id, 'name' => @conversation.inbox.name },
        'conversation_id' => @conversation.id,
        'contact' => { 'id' => contact.id, 'name' => contact.name, 'phone' => phone },
        'data' => @session.data || {},
        'ad' => ad,
        'started_at' => @session.created_at.utc.iso8601,
        'finished_at' => Time.current.utc.iso8601
      }.merge(@extra)
    end

    private

    def outcome_for(code)
      return :done if code.between?(200, 299)
      return :pending if code == 429 || code >= 500

      Rails.logger.warn("[Automations::Webhook] refused session=#{@session.id} status=#{code}")
      :human
    end

    def headers
      out = { 'Content-Type' => 'application/json', 'User-Agent' => USER_AGENT, 'X-Automation-Session' => @session.id }
      out['X-Automation-Token'] = @action['token'].to_s if @action['token'].present?
      out
    end

    def contact
      @conversation.contact
    end

    # Digits only, with the country code; the WhatsApp id when the contact has no phone saved.
    def phone
      digits = contact.phone_number.to_s.gsub(/\D/, '')
      digits = @conversation.contact_inbox&.source_id.to_s.gsub(/\D/, '') if digits.blank?
      digits.presence
    end

    def ad
      signal = @session.entry_message&.content_attributes&.dig('lead_acquisition') || {}
      {
        'ctwa_clid' => signal['ctwa_clid'], 'source_id' => signal['ad_source_id'], 'source_url' => signal['ad_source_url'],
        'source_type' => signal['ad_source_type'], 'clicked_at' => signal['occurred_at']
      }.compact
    end
  end
end
