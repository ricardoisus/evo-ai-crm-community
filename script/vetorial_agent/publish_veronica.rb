# Usage: VERONICA_DIR=/path/with/files rails runner script/vetorial_agent/publish_veronica.rb
dir = ENV.fetch('VERONICA_DIR')
read = ->(name) { File.read(File.join(dir, name), encoding: 'UTF-8') }
revision = VetorialAgent::PublishPersona.call(
  VetorialAgent::Deployment.find_by!(slug: ENV.fetch('VETORIAL_AGENT_SLUG', 'vetorial')),
  name: 'Verônica', version: '2.0', prompt: read.call('prompt.md'), contract: JSON.parse(read.call('acoes.json')),
  analyst_prompt: read.call('analista.md'), analyst_schema: JSON.parse(read.call('analista.json'))
)
puts "revision=#{revision.number} sha256=#{revision.sha256}"
