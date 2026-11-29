# frozen_string_literal: true

class Api::V1::WhatsappTrackingController < Api::V1::BaseController
  require_permissions({
    inboxes: 'automation_rules.read', rules: 'automation_rules.read', create_rule: 'automation_rules.create', update_rule: 'automation_rules.update',
    publish: 'automation_rules.update', pause: 'automation_rules.update', simulate: 'automation_rules.read',
    destinations: 'automation_rules.read', create_destination: 'automation_rules.create',
    update_destination: 'automation_rules.update', history: 'automation_rules.read', retry_delivery: 'automation_rules.update'
  })

  before_action :require_admin
  before_action :load_inbox, except: :inboxes
  before_action :load_rule, only: %i[update_rule publish pause simulate]

  rescue_from ActiveRecord::RecordInvalid do |error|
    error_response(ApiErrorCodes::VALIDATION_ERROR, 'Configuração inválida', details: error.record.errors.full_messages,
                   status: :unprocessable_entity)
  end

  rescue_from ActiveRecord::StaleObjectError do
    error_response('conflict', 'A regra mudou. Atualize a página.', status: :conflict)
  end

  def inboxes
    boxes = Inbox.where(channel_type: 'Channel::Whatsapp').order(:name, :id).select { |box| WhatsappTracking::Capture.cra_inbox?(box) }
    success_response(data: boxes.map do |box|
      { 'id' => box.id, 'name' => box.name, 'instance_name' => box.channel.provider_config['instance_name'] }
    end)
  end

  def rules
    items = inbox_rules.order(created_at: :desc, id: :desc).map { |rule| rule_data(rule) }
    success_response(data: items, meta: { runtime_mode: runtime_mode, last_match_at: last_match_at })
  end

  def create_rule
    rule = inbox_rules.create!(rule_params)
    success_response(data: rule_data(rule), status: :created)
  end

  def update_rule
    mutate_rule { @rule.update!(rule_params) }
  end

  def publish
    mutate_rule { @rule.publish! }
  end

  def pause
    mutate_rule { @rule.update!(active: false) }
  end

  def simulate
    event = params.require(:event).permit(:trigger, :pipeline_id, :stage_id, :from_stage_id, :origin,
                                         :message_type, :private, :imported, :confirmed, :text).to_h.reject { |_, value| value == '' }
    event['trigger'] ||= @rule.draft['trigger']
    result = @rule.simulate(event)
    data = { result: result }
    data[:failed_filters] = @rule.failed_filters(event) if result == :filter_mismatch
    success_response(data: data)
  end

  def destinations
    success_response(data: inbox_destinations.order(:name, :id).map { |destination| destination_data(destination) })
  end

  def create_destination
    destination = inbox_destinations.create!(destination_params)
    success_response(data: destination_data(destination), status: :created)
  end

  def update_destination
    destination = inbox_destinations.find(params[:id])
    destination.update!(destination_params.except(:dataset_id))
    success_response(data: destination_data(destination))
  end

  def history
    response.headers['Cache-Control'] = 'no-store'
    scope = WhatsappTrackingDelivery.where(inbox_id: @inbox.id).includes(:receipts).order(created_at: :desc, id: :desc)
    scope = filtered_history(scope)
    page = (Integer(params[:page], exception: false) || 1).clamp(1, 100_000)
    per_page = 25
    records = scope.offset((page - 1) * per_page).limit(per_page)
    stages = stage_names(records)
    success_response(data: records.map { |delivery| delivery_data(delivery, stages) },
                     meta: { page: page, per_page: per_page, total_count: scope.count })
  end

  def retry_delivery
    delivery = WhatsappTrackingDelivery.find_by!(inbox_id: @inbox.id, id: params[:id])
    unless delivery.retry_manually
      return error_response('conflict', 'Entrega indisponível para nova tentativa', status: :conflict)
    end

    success_response(data: delivery_data(delivery))
  end

  private

  def runtime_mode
    return 'production' if WhatsappTracking::DeliveryMode.production_inbox_ids.include?(@inbox.id)
    return 'observation' if WhatsappTracking::DeliveryMode.capture_inbox_ids.include?(@inbox.id)

    'disabled'
  end

  def filtered_history(scope)
    %i[status mode dataset_id].each { |key| scope = scope.where(key => params[key]) if params[key].is_a?(String) }
    scope = scope.where("event ->> 'event_name' = ?", params[:event_name]) if params[:event_name].is_a?(String)
    if params[:origin].is_a?(String)
      source = params[:origin] == 'ctwa' ? 'business_messaging' : params[:origin]
      scope = scope.where("event ->> 'action_source' = ?", source)
    end
    within_period(scope)
  end

  # The period refers to the event time, which is what identifies a conversion.
  def within_period(scope)
    { from: '>=', to: '<=' }.each do |key, operator|
      time = time_param(key)
      scope = scope.where("(event ->> 'event_time')::bigint #{operator} ?", time.to_i) if time
    end
    scope
  end

  def time_param(key)
    Time.iso8601(params[key]) if params[key].is_a?(String)
  rescue ArgumentError
    nil
  end

  # Tells whether the capture is alive; imported receipts have no rule.
  def last_match_at
    WhatsappTrackingDelivery.where(inbox_id: @inbox.id).where.not(rule_name: nil).maximum(:created_at)&.utc&.iso8601
  end

  def require_admin
    head :forbidden unless Current.user&.administrator?
  end

  def load_inbox
    @inbox = Inbox.find(params[:inbox_id])
    head :not_found unless WhatsappTracking::Capture.cra_inbox?(@inbox)
  end

  def load_rule
    @rule = inbox_rules.find(params[:id])
  end

  def inbox_rules
    WhatsappTrackingRule.where(inbox_id: @inbox.id)
  end

  def inbox_destinations
    WhatsappTrackingDestination.where(inbox_id: @inbox.id)
  end

  def mutate_rule
    @rule.with_lock do
      raise ActiveRecord::StaleObjectError.new(@rule, 'update') unless params[:lock_version] == @rule.lock_version

      yield
    end
    success_response(data: rule_data(@rule))
  end

  def rule_params
    params.permit(:name, draft: [:trigger, :frequency, :event_name, :destination_id, :mode,
                                { filters: WhatsappTracking::RuleMatcher::FILTERS.keys, text: %i[operator value] }]).to_h
  end

  def destination_params
    params.permit(:name, :dataset_id, :credential_ref).to_h
  end

  def rule_data(rule)
    rule.attributes.slice('id', 'name', 'inbox_id', 'draft', 'published', 'active', 'lock_version', 'updated_at')
        .merge('publish_problems' => rule.publish_problems)
  end

  def destination_data(destination)
    destination.attributes.slice('id', 'name', 'inbox_id', 'dataset_id').merge(
      'channel' => WhatsappTracking::CraRouting.channel(destination.dataset_id),
      'credential_configured' => ENV[destination.credential_ref].present?
    )
  end

  def stage_names(deliveries)
    PipelineStage.where(id: deliveries.filter_map(&:stage_id)).pluck(:id, :name).to_h
  end

  def delivery_data(delivery, stages = stage_names([delivery]))
    delivery.attributes.slice('id', 'event_id', 'dataset_id', 'mode', 'status', 'attempt_count', 'available_at', 'created_at',
                              'rule_name').merge(
      'event_name' => delivery.event['event_name'],
      'event_time' => delivery.event['event_time'] && Time.at(delivery.event['event_time']).utc.iso8601,
      'origin' => delivery.event['action_source'] == 'business_messaging' ? 'ctwa' : delivery.event['action_source'],
      'retryable' => delivery.retryable_manually?,
      'trigger' => delivery.rule_trigger, 'stage_name' => stages[delivery.stage_id],
      'receipts' => delivery.receipts.sort_by(&:attempt_number).map do |receipt|
        receipt.attributes.slice('attempt_number', 'status', 'http_status', 'error_code', 'error_subcode', 'created_at')
      end
    )
  end
end
