# Publishes prompts and the action contract together. The screen only edits
# prompt text, so a contract change goes through here, keeping history.
class VetorialAgent::PublishPersona
  def self.call(deployment, name:, version:, prompt:, contract:, analyst_prompt:, analyst_schema:)
    deployment.with_lock do
      raise VetorialAgent::Configuration::Conflict unless deployment.control_source == 'crm'

      payload = deployment.payload.deep_dup
      payload['roles']['atendimento'].merge!('prompt' => prompt, 'prompt_version' => version, 'actions' => contract,
                                             'output_schema' => contract.fetch('output_schema'))
      payload['roles']['analista'].merge!('prompt' => analyst_prompt, 'prompt_version' => version, 'output_schema' => analyst_schema)
      VetorialAgent::Configuration.new(deployment).replace(payload) unless payload['roles'] == deployment.payload['roles']
      deployment.profiles.where(role: 'atendimento').find_each { |profile| profile.update!(name: name) }
      deployment.agent_bot.update!(name: name)
      deployment.active_revision
    end
  end
end
