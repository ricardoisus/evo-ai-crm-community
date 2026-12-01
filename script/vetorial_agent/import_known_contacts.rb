# Usage: KNOWN_FILE=/path/phones.txt rails runner script/vetorial_agent/import_known_contacts.rb
# One phone per line (history exported from Evolution). CRM contacts are added too.
deployment = VetorialAgent::Deployment.find_by!(slug: ENV.fetch('VETORIAL_AGENT_SLUG', 'vetorial'))
history = File.readlines(ENV.fetch('KNOWN_FILE'), chomp: true)
crm = Contact.where.not(phone_number: [nil, '']).pluck(:phone_number)
added = VetorialAgent::KnownContact.import(deployment, history + crm)
puts "added=#{added} total=#{VetorialAgent::KnownContact.where(deployment_id: deployment.id).count}"
