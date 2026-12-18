# Usage: CONVERSATION_IDS=id1,id2 [DRY_RUN=1] rails runner script/vetorial_agent/import_history.rb
# Copies provider-only WhatsApp history into the CRM for the listed conversations (see HistoryImport).
# Aborts if an agent event, outbound command or state changed in the listed conversations.
ids = ENV.fetch('CONVERSATION_IDS').split(',').map(&:strip).reject(&:empty?)
dry = ENV['DRY_RUN'].present?

# The import itself must never send, hand off, change agent state or create an agent event. Other agent
# work (such as the analyst writing a private note) may happen at the same time and is not compared.
OUTBOUND = %w[send typing notify handoff silent].freeze
snapshot = lambda do
  states = VetorialAgent::State.where(conversation_id: ids).order(:conversation_id).pluck(:conversation_id, :version, :paused, :reason)
  [VetorialAgent::Event.where(conversation_id: ids).count, VetorialAgent::Command.where(conversation_id: ids, kind: OUTBOUND).count, states]
end

before = snapshot.call
ids.each do |id|
  conversation = Conversation.find(id)
  result = VetorialAgent::HistoryImport.new(conversation, VetorialAgent::HistoryImport.fetch(conversation)).call(dry_run: dry)
  note = dry ? ' (simulacao)' : ''
  puts "H #{id[0, 8]} provider=#{result.provider} ja_no_crm=#{result.existing} criadas=#{result.created} sem_texto=#{result.empty}#{note}"
end
abort('H ERRO: estado, evento ou envio mudou durante a importacao') unless snapshot.call == before
puts 'H ok: nenhum evento, envio ou estado do agente mudou'
