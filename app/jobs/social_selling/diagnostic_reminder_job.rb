# Lembrete único do diagnóstico pelo Direct ("Ficou faltando pouco..."), agendado por SocialSelling::Diagnostic.after_bot_reply.
class SocialSelling::DiagnosticReminderJob < ApplicationJob
  queue_as :default

  def perform(conversation_id, after_message_id)
    conversation = Conversation.find_by(id: conversation_id)
    return unless conversation

    result = SocialSelling::Diagnostic.remind!(conversation, after_message_id)
    Rails.logger.info("[Diagnostic] lembrete conversa=#{conversation.id} resultado=#{result}")
  end
end
