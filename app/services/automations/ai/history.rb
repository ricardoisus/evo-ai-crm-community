# frozen_string_literal: true

module Automations
  module Ai
    # The conversation as the model reads it: what was said by both sides, never the internal notes.
    module History
      LIMIT = 40

      module_function

      def messages(conversation)
        conversation.messages.where(private: false, message_type: %i[incoming outgoing])
                    .includes(:attachments).reorder(created_at: :desc).limit(LIMIT).to_a.reverse
      end

      def build(conversation)
        messages(conversation).filter_map do |message|
          content = text_of(message)
          { 'role' => message.incoming? ? 'user' : 'assistant', 'content' => content } if content.present?
        end
      end

      def text_of(message)
        parts = [message.content.to_s.strip.presence]
        parts += message.attachments.map { |attachment| describe(attachment) }
        parts.compact.join("\n")
      end

      def describe(attachment)
        return '[enviou uma imagem]' if attachment.image?
        return '[enviou um arquivo]' unless attachment.audio?

        text = attachment.meta&.[]('transcribed_text').presence
        text ? "[áudio] #{text}" : '[áudio que não foi possível ouvir]'
      end
    end
  end
end
