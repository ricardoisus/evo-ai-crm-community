# frozen_string_literal: true

module Automations
  # Runs the CRM actions an automation configured for a Typebot result.
  # Returns :done, :pending (the CRM card is not created yet; try again later) or :human
  # when a person has to take over.
  class Actions
    def self.run(session, result)
      new(session).run(result)
    end

    def initialize(session)
      @session = session
      @automation = session.automation
      @conversation = session.conversation
    end

    def run(result)
      @result = result
      @automation.actions.fetch(result, []).each do |action|
        outcome = perform(action)
        return :pending if outcome == :pending
        return :human unless outcome == :done
      end
      :done
    rescue StandardError => e
      # Class only: the message may carry lead data.
      Rails.logger.warn("[Automations::Actions] action failed error=#{e.class}")
      :human
    end

    private

    def perform(action)
      case action['type']
      when 'move_to_stage' then move_to_stage(action['stage_id'])
      when 'add_labels' then add_labels(action['labels'])
      when 'cra_qualified' then cra_qualified
      when 'webhook' then Automations::Webhook.call(@session, action, @result)
      # handoff_human, unknown types and (until Task 9 wires it) handoff_ai go to a person.
      else :human
      end
    end

    # Assumes the acquisition stage is the pipeline's first stage.
    # A card the team already moved off the pipeline's first stage keeps its stage.
    def move_to_stage(stage_id)
      stage = PipelineStage.find(stage_id)
      card = open_card(stage.pipeline_id)
      first_stage_id = stage.pipeline.pipeline_stages.ordered.pick(:id)
      card.move_to_stage(stage) if card && card.pipeline_stage_id == first_stage_id && card.pipeline_stage_id != stage.id
      :done
    end

    def open_card(pipeline_id)
      scope = PipelineItem.active.where(pipeline_id: pipeline_id)
      contact_id = @conversation.contact_id
      scope.where(primary_contact_id: contact_id).or(scope.where(contact_id: contact_id))
           .or(scope.where(conversation_id: @conversation.id)).order(:created_at).first
    end

    def add_labels(labels)
      @conversation.add_labels(labels)
      :done
    end

    def cra_qualified
      result = CraQualification::Qualifier.call(conversation: @conversation, entry_message: @session.entry_message,
                                                simulate_events: @automation.status == 'test')
      case result
      when :done then :done
      when :pending then :pending
      else :human
      end
    end
  end
end
