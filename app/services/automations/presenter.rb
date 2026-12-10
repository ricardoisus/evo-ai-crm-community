# frozen_string_literal: true

module Automations
  # JSON shape of an automation for the settings screen. Never includes lead answers
  # or contact data: only counts and conversation ids.
  module Presenter
    LOCKED_WHEN_ACTIVE = %w[inbox_id trigger typebot_public_id actions wait_seconds expiry_seconds ai_handoff].freeze
    EDITABLE_WHEN_ACTIVE = %w[name client priority test_numbers].freeze
    STUCK_AFTER = 10.minutes

    module_function

    def automation(automation, stats:, overlap:)
      {
        'id' => automation.id, 'name' => automation.name, 'client' => automation.client,
        'inbox_id' => automation.inbox_id, 'inbox_name' => automation.inbox&.name,
        'channel_type' => automation.inbox&.channel_type,
        'trigger' => automation.trigger, 'priority' => automation.priority,
        'typebot_public_id' => automation.typebot_public_id, 'actions' => automation.actions,
        'wait_seconds' => automation.wait_seconds, 'expiry_seconds' => automation.expiry_seconds,
        'ai_handoff' => automation.ai_handoff, 'test_numbers' => automation.test_numbers,
        'settings' => automation.settings || {},
        'status' => automation.status, 'activated_at' => automation.activated_at&.utc&.iso8601,
        'lock_version' => automation.lock_version, 'overlap' => overlap, 'stats' => stats,
        'locked_fields' => automation.status == 'active' ? LOCKED_WHEN_ACTIVE : []
      }
    end

    def stats_by_automation(ids)
      counts = AutomationSession.where(automation_id: ids).group(:automation_id, :state).count
      stuck = AutomationSession.where(automation_id: ids, state: %w[pending inflight])
                               .where('updated_at < ?', STUCK_AFTER.ago).group(:automation_id).count
      ids.index_with do |id|
        by_state = AutomationSession::STATES.index_with { |state| counts[[id, state]].to_i }
        { 'open' => by_state.values_at(*AutomationSession::OPEN_STATES).sum, 'done' => by_state['done'],
          'human' => by_state['human'], 'stuck' => stuck[id].to_i }
      end
    end

    # Other active automations in the same inbox with the same priority: the gatekeeper
    # would pick one by creation time, so the screen warns.
    def overlaps(automations)
      active = automations.select { |a| a.status == 'active' }.group_by { |a| [a.inbox_id, a.priority] }
      automations.to_h do |a|
        peers = a.status == 'active' ? active[[a.inbox_id, a.priority]].reject { |o| o.id == a.id }.map(&:id) : []
        [a.id, peers]
      end
    end

    def session(session)
      {
        'id' => session.id, 'conversation_id' => session.conversation_id, 'state' => session.state,
        'result' => session.result, 'answers_count' => Array(session.answers).size,
        'typed' => session.typed_at.present?, 'created_at' => session.created_at.utc.iso8601,
        'updated_at' => session.updated_at.utc.iso8601, 'expires_at' => session.expires_at&.utc&.iso8601
      }
    end
  end
end
