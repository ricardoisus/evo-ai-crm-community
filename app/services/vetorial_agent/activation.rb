# All challenges are persisted and consumed under the deployment mutation lock.
class VetorialAgent::Activation
  def initialize(profile, actor_id:)
    @profile, @deployment, @actor_id = profile, profile.deployment, actor_id
  end

  def challenge
    @deployment.with_lock do
      raise VetorialAgent::Configuration::Conflict unless @deployment.control_source == 'crm'
      nonce = SecureRandom.hex(32)
      @deployment.audits.create!(action: 'activation_challenge', idempotency_key: Digest::SHA256.hexdigest(nonce),
        actor_id: @actor_id, request_sha256: @deployment.active_revision.sha256,
        response: { profile_id: @profile.id, used: false }, expires_at: 60.seconds.from_now)
      { nonce: nonce, expires_in: 60, phrase: 'ATIVAR PARA TODOS' }
    end
  end

  def apply(input)
    mode = input.fetch('mode')
    raise ArgumentError unless %w[off pilot all].include?(mode)
    raise VetorialAgent::Configuration::Conflict unless @deployment.control_source == 'crm' || mode == 'off'
    if @deployment.control_source != 'crm' && %w[allowlist internal_numbers].any? { |key| input.key?(key) }
      raise VetorialAgent::Configuration::Conflict
    end
    if mode == 'all'
      challenge = @deployment.audits.find_by(action: 'activation_challenge', idempotency_key: Digest::SHA256.hexdigest(input['nonce'].to_s))
      raise ArgumentError unless challenge && challenge.actor_id == @actor_id && challenge.expires_at > Time.current &&
        challenge.request_sha256 == @deployment.active_revision.sha256 && challenge.response['profile_id'] == @profile.id &&
        challenge.response['used'] == false && input['phrase'] == 'ATIVAR PARA TODOS' && input['confirm'] == true
      challenge.update!(response: challenge.response.merge('used' => true))
    end
    payload = @deployment.payload.deep_dup
    payload['activation'][@profile.role] = mode
    %w[allowlist internal_numbers].each { |key| payload['activation'][key] = input[key] if input.key?(key) }
    apply_audience(payload['activation'], input)
    apply_notify_number(payload['activation'], input)
    VetorialAgent::Configuration.new(@deployment, actor_id: @actor_id).replace(payload)
  end

  private

  # "New" means unknown before this instant; turning the rule on again keeps it.
  def apply_audience(activation, input)
    return unless input.key?('new_contacts_only')
    return activation.delete('new_contacts_since') unless ActiveModel::Type::Boolean.new.cast(input['new_contacts_only'])

    # Without the imported history every old client would look new.
    raise ArgumentError unless VetorialAgent::KnownContact.exists?(deployment_id: @deployment.id)

    activation['new_contacts_since'] ||= Time.current.to_i
  end

  # The person who receives the alerts is never attended by the agent.
  def apply_notify_number(activation, input)
    if input.key?('notify_number')
      input['notify_number'].blank? ? activation.delete('notify_number') : activation['notify_number'] = input['notify_number']
    end
    activation['internal_numbers'] |= [activation['notify_number']] if activation['notify_number']
  end
end
