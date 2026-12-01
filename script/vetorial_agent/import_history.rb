# Usage: CONVERSATION_IDS=id1,id2 [DRY_RUN=1] rails runner script/vetorial_agent/import_history.rb
# Copies provider-only WhatsApp history into the CRM for the listed conversations (see HistoryImport).
# Aborts the whole run if any agent event, command or state changed, or any message was sent.
ids = ENV.fetch('CONVERSATION_IDS').split(',').map(&:strip).reject(&:empty?)
dry = ENV['DRY_RUN'].present?

snapshot = lambda do
  states = VetorialAgent::State.where(conversation_id: ids).order(:conversation_id).pluck(:conversation_id, :version, :paused, :reason)
  [VetorialAgent::Event.count, VetorialAgent::Command.count, states,
   Conversation.where(id: ids).order(:id).pluck(:id, :status, :assignee_id, :last_activity_at, :agent_last_seen_at)]
end

before = snapshot.call
ids.each do |id|
  conversation = Conversation.find(id)
  result = VetorialAgent::HistoryImport.new(conversation, VetorialAgent::HistoryImport.fetch(conversation)).call(dry_run: dry)
  note = dry ? ' (simulacao)' : ''
  puts "H #{id[0, 8]} provider=#{result.provider} ja_no_crm=#{result.existing} criadas=#{result.created} sem_texto=#{result.empty}#{note}"
end
abort('H ERRO: estado, eventos ou comandos mudaram durante a importacao') unless snapshot.call == before
puts 'H ok: nenhum evento, comando, estado ou atividade mudou'
