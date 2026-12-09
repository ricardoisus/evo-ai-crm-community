# Transcrição de áudio por canal: só liga onde há agente de IA e alguém ativou.
# O valor padrão (false) mantém todos os canais como estavam.
class AddAudioTranscriptionEnabledToAgentBotInboxes < ActiveRecord::Migration[7.1]
  def change
    add_column :agent_bot_inboxes, :audio_transcription_enabled, :boolean, default: false, null: false
  end
end
