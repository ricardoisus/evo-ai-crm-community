# frozen_string_literal: true

module CraQualification
  # Moves the lead's card to the qualified stage once the triage qualified it.
  # Returns :done, :handoff (a human takes over) or :pending (the acquisition
  # worker still has to create the card; try again later).
  class Qualifier
    def self.call(conversation:, entry_message:, simulate_events: false)
      new(conversation, entry_message, simulate_events).call
    end

    def initialize(conversation, entry_message, simulate_events)
      @simulate_events = simulate_events
      @conversation = conversation
      @entry_message = entry_message
    end

    def call
      rule = LeadAutomations::CraAcquisition.rule_for(@conversation.inbox)
      return :handoff unless rule&.active?

      signal = ad_signal
      return :handoff unless signal

      move_card(rule, signal)
    end

    private

    def move_card(rule, signal)
      # Same lock as the acquisition worker, so only one of them creates the card.
      contact = @conversation.contact.lock!
      cards = open_cards(rule, contact)
      return :pending if cards.empty? && card_on_the_way?(contact)

      cards = [create_card(rule, contact)] if cards.empty?
      cards.one? ? qualify(rule, cards.first, signal) : :handoff
    end

    # The ad origin of the first message, with or without the click ID.
    def ad_signal
      entry = @entry_message
      signal = entry.content_attributes.fetch('lead_acquisition', {})
      signal if Flow.ad_entry?(signal) && signal['provider_message_id'] == entry.source_id &&
                signal['instance_id'] == LeadAutomations::CraAcquisition::INSTANCE_ID
    end

    def open_cards(rule, contact)
      scope = PipelineItem.active.where(pipeline_id: rule.pipeline_id)
      cards = scope.where(primary_contact_id: contact.id).or(scope.where(contact_id: contact.id))
                   .or(scope.where(conversation_id: @conversation.id))
      acquisition = acquisition_for(contact)
      projected = cards.where("custom_fields #>> '{cra_projection,scope_event_id}' = ?", acquisition&.id.to_s).lock.limit(2).to_a
      projected.presence || cards.lock.limit(2).to_a
    end

    def acquisition_for(contact)
      LeadAcquisitionScopeEvent.find_by(scope_key: 'client:cra', contact_id: contact.id)
    end

    # A click lead gets its card from the acquisition worker. Other ad leads do not.
    def card_on_the_way?(contact)
      acquisition = acquisition_for(contact)
      acquisition&.source == 'ctwa' && acquisition.status == 'pending'
    end

    def create_card(rule, contact)
      card = PipelineItem.new(pipeline_id: rule.pipeline_id, pipeline_stage_id: rule.pipeline_stage_id, contact: contact,
                              primary_contact: contact, owner_id: rule.owner_id, value: 0, currency: 'BRL',
                              title: rule.title_template.gsub('{{contact_name}}', contact.name.to_s).first(160),
                              custom_fields: { 'cra_inbox_id' => @conversation.inbox_id })
      card.lead_automation_context = true
      card.label_list = Label.where(id: rule.label_ids).pluck(:title)
      card.save!
      card.deal_conversations.create!(conversation: @conversation)
      card.lead_automation_context = nil
      card
    end

    def qualify(rule, card, signal)
      stage = PipelineStage.where(pipeline_id: rule.pipeline_id).where('lower(name) = ?', 'pré-qualificado').sole
      card.cra_qualification_signal = signal
      # Test mode: the card moves for real, the Meta events are only logged.
      card.simulated_qualification = @simulate_events
      if card.pipeline_stage_id == stage.id
        # Already there: the stage entry may have happened without proof of origin.
        WhatsappTracking::Capture.qualification(card) unless @simulate_events
      elsif card.pipeline_stage_id == rule.pipeline_stage_id
        return :handoff unless card.move_to_stage(stage)
      else
        return :handoff
      end
      log_simulation
      :done
    end

    def log_simulation
      return unless @simulate_events

      Rails.logger.info("[CraQualification::Qualifier] simulated events for conversation #{@conversation.id}")
    end
  end
end
