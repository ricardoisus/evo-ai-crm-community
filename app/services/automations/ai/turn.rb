# frozen_string_literal: true

module Automations
  module Ai
    # One reply of the AI to everything the person said since it last answered.
    class Turn < Exchange
      QUIET = 15.seconds
      MAX_REPLY = 500
      FORBIDDEN = /R\$|%|https?:|www\.|\b[\w-]+\.(?:com|br|net|org)\b/i
      UNHEARD_TEXT = 'Não consegui ouvir o seu áudio. Pode me responder digitando, por favor?'
      UNAVAILABLE_TEXT = 'Um especialista do CR Advogados vai continuar o seu atendimento em breve.'
      RESULT_LABELS = { 'qualificado' => 'qualificado', 'nao_qualificado' => 'não qualificado' }.freeze

      def call
        inbound = claim
        return unless inbound

        transcribe_audios
        return ask_for_text(inbound) if unheard?

        apply(read_model(pending_question(@session.ai_facts)), inbound)
      rescue Unavailable
        unavailable(inbound)
      rescue StandardError => e
        # Stays 'inflight': the sweep hands it to the team after 2 minutes, without resending.
        Rails.logger.warn("[Automations::Ai::Turn] failed (#{e.class})")
        nil
      end

      private

      def claim
        locked do
          next unless claimable?
          next expire if @session.expires_at <= Time.current
          next hand_to_team if taken_over?

          @session.update!(state: 'inflight')
          @session.reload.last_inbound_at
        end
      end

      def claimable?
        @session.state == 'pending' && @session.ai_since.present? && @automation.ai_session?(@session) &&
          @session.last_inbound_at.present? && @session.last_inbound_at <= QUIET.ago
      end

      def expire
        Automations::Handoff.call(@session, :expired)
        nil
      end

      # --- Recorded answers ---------------------------------------------------

      def transcribe_audios
        History.messages(@conversation).select { |m| m.incoming? && m.created_at >= @session.created_at }
               .flat_map { |m| m.attachments.to_a }
               .each { |attachment| transcribe(attachment) }
      end

      def transcribe(attachment)
        return unless attachment.audio? && attachment.meta&.[]('transcribed_text').blank?

        text = client.transcribe(attachment)
        @session.touch # transcriptions take time; the 2-minute inflight rule restarts with each one
        attachment.update!(meta: (attachment.meta || {}).merge('transcribed_text' => text)) if text
      end

      # Everything since the last answer is audio that could not be transcribed.
      def unheard?
        batch = History.messages(@conversation).reverse.take_while(&:incoming?)
        batch.any? && batch.all? do |message|
          message.content.blank? && message.attachments.any? &&
            message.attachments.all? { |a| a.audio? && a.meta&.[]('transcribed_text').blank? }
        end
      end

      def ask_for_text(inbound)
        return to_team(inbound, 'handoff:invalid_limit', 'A IA não conseguiu ouvir os áudios.') if @session.ai_unclear_count >= 1

        answer(inbound, UNHEARD_TEXT, @session.ai_facts, unclear: true)
      end

      # --- What the model read ------------------------------------------------

      def apply(reply, inbound)
        facts = merged_facts(reply)
        result = Qualification.result(facts['situacao'], facts['doenca'])

        if reply.intent == 'wants_human'
          to_team(inbound, 'handoff:human_request', 'Pediu para falar com uma pessoa.', facts)
        elsif reply.intent == 'not_interested'
          refused(inbound, facts)
        elsif result
          complete(inbound, facts, result)
        elsif reply.intent == 'unclear' && @session.ai_unclear_count >= 1
          to_team(inbound, 'handoff:invalid_limit', 'A IA não entendeu as respostas.', facts)
        else
          answer(inbound, safe_reply(reply.reply, facts), facts, unclear: reply.intent == 'unclear')
        end
      end

      def safe_reply(text, facts)
        text = text.to_s.gsub(/\s*[—–]\s*/, ', ').strip
        text.blank? || text.length > MAX_REPLY || text.match?(FORBIDDEN) ? pending_question(facts) : text
      end

      def answer(inbound, text, facts, unclear:)
        return unless still_current?(inbound)

        id = send_text(text)
        return if id.blank?

        settle(inbound, state: 'waiting', provider_id: id, ai_facts: facts,
                        ai_unclear_count: unclear ? @session.ai_unclear_count + 1 : 0)
      end

      def complete(inbound, facts, result)
        return unless still_current?(inbound)

        send_text(@automation.ai_takeover['closing_text'])
        outcome = Automations::Actions.run(@session, result)
        note('Pré-qualificação feita pela IA', facts, result)
        state = { done: 'done', pending: 'move' }.fetch(outcome, 'human')
        settle(inbound, state: state, result: result, ai_facts: facts)
      end

      def refused(inbound, facts)
        return unless still_current?(inbound)

        note('Disse que não quer seguir.', facts)
        settle(inbound, state: 'done', result: 'recusou', ai_facts: facts)
      end

      def to_team(inbound, result, headline, facts = @session.ai_facts)
        return unless still_current?(inbound)

        reply = @automation.human_reply_text
        send_text(reply) if reply
        note(headline, facts)
        settle(inbound, state: 'human', result: result, ai_facts: facts)
      end

      def unavailable(inbound)
        return unless still_current?(inbound)

        send_text(UNAVAILABLE_TEXT)
        note('IA indisponível: a pessoa espera um especialista.', @session.ai_facts)
        settle(inbound, state: 'human', result: 'handoff:ai_unavailable')
      end

      # Internal note for the team: never sent to the person.
      def note(headline, facts, result = nil)
        lines = [headline,
                 facts['situacao'] && "Situação: #{Qualification::SITUACAO_LABELS[facts['situacao']]}",
                 facts['doenca'] && "Saúde: #{Qualification::DOENCA_LABELS[facts['doenca']]}",
                 result && "Resultado: #{RESULT_LABELS[result]}"]
        @conversation.messages.create!(
          inbox: @conversation.inbox, content: lines.compact.join("\n"), message_type: :outgoing, private: true,
          source: :imported, status: :sent, content_attributes: { 'automation' => true }
        )
      end
    end
  end
end
