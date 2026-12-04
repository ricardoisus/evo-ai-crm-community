# frozen_string_literal: true

module CraQualification
  class Delivery
    def initialize(session)
      @session = session
      @conversation = session.conversation
      @channel = @conversation.inbox.channel
    end

    def call
      # The greeting is followed at once by the first question.
      send_next if send_next == 'welcome'
    end

    private

    # Returns the step that was delivered, if any.
    def send_next
      # Same lock order as the attached inbox webhook. Commit the send intent
      # before the HTTP call, so stale jobs cannot resend an ambiguous request.
      token = synchronize { claim }
      synchronize { deliver(token) } if token
    end

    def synchronize
      @channel.with_lock do
        @conversation.with_lock do
          @session.reload
          yield
        end
      end
    end

    def claim
      return if @session.state.in?(%w[done human])
      return handoff unless available?
      return handle_inflight if @session.state == 'inflight'
      return move_card if @session.state == 'move'
      return unless @session.state == 'pending'

      @session.update!(state: 'inflight')
      @session.token
    end

    def available?
      since = Flow.enabled_since(@channel)
      since && @conversation.created_at >= since && @conversation.open? && @conversation.assignee_id.nil? &&
        @session.expires_at.future? && @session.entry_message &&
        @conversation.messages.outgoing.where('created_at >= ?', @session.entry_message.created_at).all? do |message|
          message.content_attributes['cra_qualification'] == true || Flow.greeting?(message)
        end
    end

    def handle_inflight
      handoff if @session.updated_at < 2.minutes.ago
      nil
    end

    def handoff
      @session.update!(state: 'human')
      nil
    end

    def deliver(token)
      return unless @session.state == 'inflight' && @session.token == token
      return handoff unless available?

      id = @channel.provider_service.send_cra_qualification(@conversation.contact_inbox.source_id, @session.step, token)
      # A matching selection can still prove delivery after a missing acknowledgement.
      return if id.blank?

      step = @session.step
      store_outgoing(id)
      @session.update!(step: step == 'welcome' ? 'profile' : step, state: state_after(step), provider_id: id)
      step
    end

    def state_after(step)
      case step
      when 'welcome' then 'pending'
      when 'closing' then @session.qualified ? 'move' : 'done'
      else 'waiting'
      end
    end

    def store_outgoing(id)
      endpoint, payload = Interaction.request(@session.step, @session.token)
      content = case endpoint
                when 'sendList' then payload.fetch(:description)
                when 'sendButtons' then payload.fetch(:title)
                when 'sendText' then payload.fetch(:text)
                end
      @conversation.messages.find_or_create_by!(source_id: id) do |message|
        message.assign_attributes(inbox: @conversation.inbox, content: content, message_type: :outgoing, source: :imported,
                                  status: :sent, content_attributes: { 'whatsapp_observed' => true, 'cra_qualification' => true })
      end
    end

    def move_card
      rule = LeadAutomations::CraAcquisition.rule_for(@conversation.inbox)
      return handoff unless rule&.active?

      entry = @session.entry_message
      signal = entry.content_attributes.fetch('lead_acquisition', {})
      return handoff unless signal['source'] == 'ctwa' && signal['provider_message_id'] == entry.source_id &&
                            signal['instance_id'] == LeadAutomations::CraAcquisition::INSTANCE_ID &&
                            signal['tracking_click_verified'] == true && WhatsappTracking::MetaEvent::CLICK_ID.match?(signal['ctwa_clid'])

      cards = PipelineItem.active.where(pipeline_id: rule.pipeline_id, primary_contact_id: @conversation.contact_id)
      acquisition = LeadAcquisitionScopeEvent.find_by(scope_key: 'client:cra', contact_id: @conversation.contact_id)
      return unless acquisition

      projected = cards.where("custom_fields #>> '{cra_projection,scope_event_id}' = ?", acquisition.id.to_s).lock.limit(2).to_a
      candidates = projected.presence || cards.lock.limit(2).to_a
      return if candidates.empty?
      return handoff unless candidates.one?

      card = candidates.first
      stage = PipelineStage.where(pipeline_id: rule.pipeline_id).where('lower(name) = ?', 'pré-qualificado').sole
      if card.pipeline_stage_id == rule.pipeline_stage_id && card.pipeline_stage_id != stage.id
        card.cra_qualification_signal = signal
        return handoff unless card.move_to_stage(stage)
      elsif card.pipeline_stage_id != stage.id
        return handoff
      end
      @session.update!(state: 'done')
      nil
    end
  end
end
