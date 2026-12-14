# frozen_string_literal: true

module Automations
  module Ai
    # What a turn and a reminder share. The model is called and the message is sent with no lock held, so
    # both claim the session as 'inflight' and check again before sending: nothing new from the lead and
    # nobody from the team in the conversation.
    class Exchange
      def initialize(session)
        @session = session
        @conversation = session.conversation
        @automation = session.automation
      end

      private

      def locked
        AutomationSession.transaction(requires_new: true) do
          @conversation.lock!
          @session.reload
          yield
        end
      end

      def taken_over?
        !@conversation.open? || @conversation.assignee_id.present? ||
          Automations::Authorship.team_wrote_since?(@conversation, @session.created_at)
      end

      def hand_to_team
        @session.update!(state: 'human')
        nil
      end

      # False when the claim is no longer ours, a person took over or the lead wrote again.
      def still_current?(inbound)
        locked do
          next false unless @session.state == 'inflight'
          next hand_to_team && false if taken_over?
          next true if @session.last_inbound_at == inbound

          @session.update!(state: 'pending')
          later
          false
        end
      end

      # Stores what follows a send. A message that arrived meanwhile gets its own turn.
      def settle(inbound, attrs)
        locked do
          next if @session.state.in?(%w[done human])

          if attrs[:state] == 'waiting' && @session.last_inbound_at != inbound
            attrs = attrs.except(:reminders_sent).merge(state: 'pending')
            later
          end
          @session.update!(attrs)
        end
      end

      def later
        Automations::AiTurnJob.set(wait: Automations::Ai::Turn::QUIET).perform_later(@session.id)
      end

      # The provider id, or nil when the send was not confirmed (never repeated).
      def send_text(text)
        channel.send_text(text)
      end

      def channel
        @channel ||= Automations::Channels::Whatsapp.new(@conversation)
      end

      def client
        @client ||= Client.new
      end

      def history
        History.build(@conversation)
      end

      def read_model(missing)
        client.turn(model: @automation.ai_takeover['model'], system: Prompt.system(@automation, missing), history: history)
      end

      def pending_question(facts)
        Qualification.question(facts['situacao'], facts['doenca'])
      end

      def merged_facts(reply)
        @session.ai_facts.merge({ 'situacao' => reply.situacao, 'doenca' => reply.doenca }.compact)
      end
    end
  end
end
