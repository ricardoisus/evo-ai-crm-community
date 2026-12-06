# frozen_string_literal: true

module WhatsappTracking
  # Evaluate inside the source transaction. Persist only delivery identity and
  # minimized event data, so a restart cannot lose a committed conversion.
  class Capture
    PROFILE_NAME = /\A\p{L}[\p{L}\p{M}]*(?:[ '’-]\p{L}[\p{L}\p{M}]*)*\z/

    # Both entry points run inside the write of the source record: nothing here
    # may lose a message or a stage change, so failures stay in a savepoint.
    def self.message(message, reconciling: false)
      isolated { evaluate_message(message, reconciling) }
    end

    def self.stage(item)
      isolated { evaluate_stage(item) }
    end

    # The triage qualified a lead whose card already sits in the qualified stage.
    def self.qualification(item)
      isolated { evaluate_stage(item, [nil, item.pipeline_stage_id], Time.current) }
    end

    def self.isolated
      WhatsappTrackingDelivery.transaction(requires_new: true) { yield }
    rescue StandardError => e
      Rails.logger.warn("[WHATSAPP_TRACKING] event_capture_failed error=#{e.class}")
      nil
    end

    def self.evaluate_message(message, reconciling)
      return unless message.inbox.whatsapp? && !message.private? && !history?(message) && !message.failed?
      return unless message.source_id.present? && cra_inbox?(message.inbox) && !ignored?(message.conversation.contact)

      trigger = if message.incoming? && (message.previously_new_record? || reconciling)
                  'message_received'
                elsif (message.outgoing? || message.template?) &&
                      (message.saved_change_to_source_id? || message.saved_change_to_status&.first == 'failed')
                  'message_sent'
                end
      return unless trigger

      signal = message.content_attributes['lead_acquisition'] || {}
      if trigger == 'message_received' && !reconciling && signal['tracking_click_verified'] != true &&
         (JourneyMarker::VISITOR_ID.match?(signal['visitor_id']) || signal['tracking_ad_referral'] == true)
        return CraTrackingCandidate.capture!(message, signal)
      end

      type = message.template? ? 'template' : message.attachments.first&.file_type || message.content_type
      new(message.inbox_id, message.conversation.contact).call(
        'trigger' => trigger, 'occurrence_id' => message.id,
        'occurred_at' => message.incoming? ? inbound_time(signal, message.created_at) : message.updated_at,
        'text' => message.content.to_s.gsub(JourneyMarker::BLOCK, ''), 'message_type' => type, 'confirmed' => message.source_id.present?,
        'signal' => signal
      )
    end

    # The attached inbox stores its live observations as `imported` (so generic
    # automations stay off); every other imported message is history.
    def self.history?(message)
      message.imported? && message.content_attributes['evolution_attached'] != true
    end

    def self.cra_inbox?(inbox)
      inbox&.whatsapp? &&
        inbox.channel&.provider_config&.dig('attached_instance_id') == LeadAutomations::CraAcquisition::INSTANCE_ID
    end

    # Numbers the operation never counts as leads, kept out of the repository.
    def self.ignored?(contact)
      digits = contact&.phone_number.to_s.delete('^0-9')
      ignored = ENV.fetch('WHATSAPP_TRACKING_CRA_IGNORED_PHONES', '').split(',').map { |phone| phone.delete('^0-9') }
      digits.present? && ignored.include?(digits)
    end

    def self.inbound_time(signal, fallback)
      Time.iso8601(signal['occurred_at'].to_s)
    rescue ArgumentError
      fallback
    end

    def self.evaluate_stage(item, change = item.saved_change_to_pipeline_stage_id, occurred_at = item.updated_at)
      return if item.lead_automation_context || item.simulated_qualification

      previous, current = change
      inbox_id = item.conversation&.inbox_id || item.custom_fields&.dig('cra_inbox_id') || item.cra_qualification_signal&.dig('inbox_id')
      if inbox_id.nil?
        scoped = LeadAutomationRule.kept.find_by(pipeline_id: item.pipeline_id, acquisition_scope_key: 'client:cra', active: true)
        inbox_id = scoped&.conditions&.dig('ctwa', 'inbox_id')
      end
      return unless current && inbox_id && cra_inbox?(Inbox.find_by(id: inbox_id))

      new(inbox_id, item.contact).call(
        'trigger' => 'stage_entered', 'occurrence_id' => "#{item.id}:#{occurred_at.iso8601(6)}:#{current}",
        'occurred_at' => occurred_at, 'qualification_signal' => item.cra_qualification_signal, 'pipeline_id' => item.pipeline_id, 'stage_id' => current, 'from_stage_id' => previous
      )
    end

    def initialize(inbox_id, contact)
      @inbox_id = inbox_id
      @contact = contact
    end

    def call(event)
      return unless @contact && DeliveryMode.capture_inbox_ids.include?(@inbox_id) && !self.class.ignored?(@contact)
      return unless event.fetch('occurred_at').between?(7.days.ago, 1.minute.from_now)

      acquisition = cra_acquisition(event)
      secret = ENV['WHATSAPP_TRACKING_CRA_DEDUP_SECRET']
      return false if secret.blank?

      attribution = resolve_attribution(event, acquisition, secret)
      return false unless attribution

      facts = event.merge('account_id' => @inbox_id, 'inbox_id' => @inbox_id,
                          'origin' => attribution[:action_source] == 'business_messaging' ? 'ctwa' : attribution[:action_source])
      rule_scope.find_each do |rule|
        if rule.published['event_name'] == 'MQL' && event['trigger'] == 'stage_entered'
          self.class.isolated { evaluate_mql(rule, facts, attribution, acquisition, secret) }
        else
          evaluate(rule, facts, attribution, acquisition, secret)
        end
      end
      project_site(event, attribution)
      true
    end

    private_class_method :history?, :evaluate_message, :evaluate_stage

    private

    def resolve_attribution(event, acquisition, secret)
      if event['trigger'] == 'stage_entered'
        signal = event['qualification_signal']
        verified = attribution_for(event, signal, acquisition, secret) if signal.present?
        return verified if verified&.dig(:action_source) == 'business_messaging'

        proven = CraStageAttribution.new(inbox_id: @inbox_id, contact: @contact, acquisition: acquisition)
                                    .call { |candidate| attribution_for(event, candidate, acquisition, secret) }
        return proven || triage_ad_attribution(event['qualification_signal'])
      end

      signal = event['signal'].presence || acquisition_proof(acquisition) || acquisition&.signal || {}
      attribution_for(event, signal, acquisition, secret)
    end

    # A lead qualified by the triage came from an ad even when WhatsApp sends
    # neither the click ID nor a resolvable ad: report it as a chat conversion,
    # matched by hashed contact data. A website journey keeps its consent rules.
    def triage_ad_attribution(signal)
      return unless signal && signal['visitor_id'].nil? && signal['instance_id'] == LeadAutomations::CraAcquisition::INSTANCE_ID
      return unless signal.values_at('tracking_ad_referral', 'tracking_ad_entry').include?(true)

      { action_source: 'chat', ad_referral_verified: true }
    end

    def evaluate_mql(rule, facts, attribution, acquisition, secret)
      website_facts = facts.merge('origin' => 'website')
      return unless RuleMatcher.new(rule.published.merge('account_id' => @inbox_id), website_facts).result == :matched

      website = attribution if attribution[:action_source] == 'website'
      website ||= CraStageAttribution.new(inbox_id: @inbox_id, contact: @contact, acquisition: acquisition).call do |signal|
        candidate = attribution_for(facts, signal, acquisition, secret)
        candidate if candidate&.dig(:action_source) == 'website'
      end
      return evaluate(rule, website_facts, website, acquisition, secret) if website&.dig(:client_user_agent).present?

      evaluate_crm_mql(rule, website_facts, website || attribution, acquisition, secret)
    end

    # Without a browser journey (WhatsApp ad leads never open the site) the
    # qualification is reported to the same dataset as a CRM event. It needs the
    # same proof of origin: a verified ad click or referral, or advertising consent.
    def evaluate_crm_mql(rule, facts, proof, acquisition, secret)
      return unless proof[:action_source] == 'business_messaging' || proof[:ads_consent] == true ||
                    proof[:ad_referral_verified] == true

      setup = rule.published
      target = WhatsappTrackingDestination.find_by(id: setup['destination_id'], inbox_id: @inbox_id)
      return unless target&.dataset_id == CraConversion::WEBSITE_DATASET

      scope = frequency_scope(setup['frequency'], facts, acquisition)
      return if scope.blank?

      conversion = {
        dataset_id: target.dataset_id, event_name: 'MQL', occurred_at: facts.fetch('occurred_at'),
        event_id: Digest::SHA256.hexdigest("native-wa-tracking:v1:#{rule.id}:#{scope}"),
        attribution: CraCrmProfile.new(contact: @contact, secret: secret).attribution(proof)
      }
      deliver(rule, setup, facts, target, conversion, proof[:consent_visitor_id])
    end

    def rule_scope
      WhatsappTrackingRule.where(inbox_id: @inbox_id, active: true).where.not(published: nil)
    end

    def project_site(event, attribution)
      return unless event['trigger'] == 'message_received' && attribution[:site_event_id]
      return unless DeliveryMode.production_inbox_ids.include?(@inbox_id)

      CraSiteProjection.call(message_id: event.fetch('occurrence_id'), inbox_id: @inbox_id,
                             contact: @contact, attribution: attribution)
    end

    def evaluate(rule, facts, attribution, acquisition, secret)
      setup = rule.published
      return unless setup['trigger'] == facts['trigger']

      return unless RuleMatcher.new(setup.merge('account_id' => @inbox_id), facts).result == :matched

      target = WhatsappTrackingDestination.find_by(id: setup['destination_id'], inbox_id: @inbox_id)
      return unless target

      conversion = convert(rule, setup, facts, attribution, acquisition, secret)
      return unless conversion && conversion[:dataset_id] == target.dataset_id

      deliver(rule, setup, facts, target, conversion, attribution[:consent_visitor_id])
    end

    def deliver(rule, setup, facts, target, conversion, consent_visitor_id)
      context = { rule_id: rule.id, rule_name: rule.name, rule_trigger: setup['trigger'], stage_id: facts['stage_id'] }
      delivery = { inbox_id: @inbox_id, credential_ref: target.credential_ref, context: context, **conversion }
      if setup['mode'] == 'production' && DeliveryMode.production_inbox_ids.include?(@inbox_id)
        WhatsappTrackingDelivery.enqueue!(**delivery, consent_visitor_id: consent_visitor_id)
      else
        WhatsappTrackingDelivery.observe!(**delivery)
      end
    end

    def cra_acquisition(event)
      return if event['signal'].present?

      candidate = LeadAcquisitionScopeEvent.find_by(scope_key: 'client:cra', contact_id: @contact.id)
      return unless candidate
      return candidate if candidate.signal['inbox_id'] == @inbox_id

      scoped = LeadAutomationRule.kept.find_by(id: candidate.signal['rule_id'], acquisition_scope_key: 'client:cra', active: true)
      candidate if scoped&.conditions&.dig('ctwa', 'inbox_id') == @inbox_id
    end

    def acquisition_proof(acquisition)
      return unless acquisition&.source == 'domain'

      enrichment = LeadAcquisitionEnrichment.where(scope_event_id: acquisition.id, status: 'applied').order(revision: :desc).first
      payload = enrichment&.payload
      payload if payload&.dig('source') == 'website' && payload['provider_message_id'].present? && payload['site_event_id'].present?
    end

    def attribution_for(event, signal, acquisition, secret)
      if signal['instance_id'] == LeadAutomations::CraAcquisition::INSTANCE_ID &&
         signal['tracking_click_verified'] == true && MetaEvent::CLICK_ID.match?(signal['ctwa_clid'])
        return { action_source: 'business_messaging', ctwa_clid: signal['ctwa_clid'] }
      end

      visitor_id = signal['visitor_id'] || signal.dig('acquisition', 'visitor_id')
      if visitor_id.nil? && signal['tracking_ad_referral'] == true && CraTrackingAd.exists?(ad_id: signal['source_id'], status: 'resolved')
        return { action_source: 'chat', ad_referral_verified: true }
      end

      fallback_time = acquisition&.occurred_at || event.fetch('occurred_at')
      CraSiteAttribution.new(visitor_id: visitor_id, occurred_at: self.class.inbound_time(signal, fallback_time), secret: secret).call
    end

    def convert(rule, setup, event, attribution, acquisition, secret)
      event_name = setup['event_name']
      messaging = attribution[:action_source] == 'business_messaging'
      return if (event_name == 'Lead' && messaging) || (event_name == 'LeadSubmitted' && !messaging)

      return if event_name == 'MQL' && (event['trigger'] != 'stage_entered' || attribution[:action_source] != 'website')

      qualified = event_name == 'QualifiedLead'
      return if qualified && event['trigger'] != 'stage_entered'

      if attribution[:action_source] == 'website' && attribution[:ads_consent] == true
        attribution = attribution.merge(profile_first_name_hash: profile_first_name_hash)
      end
      conversion = CraConversion.new(dedup_secret: secret).attributes(
        phone: @contact.phone_number, occurred_at: event.fetch('occurred_at'), qualified: qualified, **attribution
      )
      return conversion if qualified || (setup['frequency'] == 'contact' && conversion[:event_name] == event_name)

      scope = frequency_scope(setup['frequency'], event, acquisition)
      return if scope.blank?

      event_id = Digest::SHA256.hexdigest("native-wa-tracking:v1:#{rule.id}:#{scope}")
      conversion.merge(event_id: event_id, event_name: event_name)
    end

    def profile_first_name_hash
      name = @contact.additional_attributes&.fetch(Whatsapp::ContactIdentitySync::PUSH_NAME_KEY, nil)
      return unless name.is_a?(String)

      name = name.strip
      return unless name.length.between?(2, 80) && PROFILE_NAME.match?(name) && !Whatsapp::ContactIdentitySync.placeholder_name?(name)

      first_name = name.split.first.unicode_normalize(:nfd).downcase.gsub(/[^\p{L}]/, '')
      Digest::SHA256.hexdigest(first_name) if first_name.length >= 2
    end

    def frequency_scope(frequency, event, acquisition)
      case frequency
      when 'occurrence' then event.fetch('occurrence_id')
      when 'contact' then @contact.id
      when 'acquisition' then acquisition&.id || (event['trigger'] == 'message_received' && event.fetch('occurrence_id'))
      end
    end
  end
end
