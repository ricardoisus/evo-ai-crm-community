# frozen_string_literal: true

module Automations
  # Hints that a lead did not understand the service or came from somewhere else: media (audio, sticker, image) sent
  # instead of an answer and phrases like "I don't understand" / "who are you". Only counted when the automation has an
  # abandon_webhook; the counts feed Automations::AbandonNotice. Stores counts only, never the lead's text.
  class LeadSignals
    CONFUSION = [
      'nao estou entendendo', 'nao to entendendo', 'nao entendi', 'nao entendo', 'nao compreendi', 'como assim',
      'de onde voce', 'de onde vc', 'de onde e isso', 'de onde veio', 'quem e voce', 'quem e vc', 'quem e essa',
      'quem esta falando', 'que isso', 'o que e isso', 'o que voce quer', 'do que se trata', 'que empresa',
      'qual empresa', 'que assunto', 'voce e robo', 'vc e robo', 'e um robo', 'e robo', 'e uma maquina', 'que robo',
      'falar com gente', 'pessoa de verdade', 'numero errado', 'engano', 'nao conheco', 'nao pedi', 'nao solicitei',
      'nao me chamou', 'nao sou eu', 'nao e comigo', 'me tira da lista', 'para de me mandar', 'pare de me mandar',
      'nao quero receber'
    ].freeze

    def self.record(session, message)
      return unless session.automation.abandon_webhook

      kind = kind_of(message)
      return unless kind

      signals = session.signals.is_a?(Hash) ? session.signals : {}
      session.update!(signals: signals.merge(kind => signals[kind].to_i + 1))
    end

    def self.kind_of(message)
      text = message.content.to_s.strip
      return 'media' if text.blank? || message.attachments.any?

      'confusion' if confusion?(text)
    end

    def self.confusion?(text)
      normalized = I18n.transliterate(text.downcase).squish
      CONFUSION.any? { |phrase| normalized.include?(phrase) }
    end

    def self.total(session)
      (session.signals || {}).values.sum(&:to_i)
    end
  end
end
