class Api::V1::VetorialConversationControlsController < Api::V1::BaseController
  require_permissions({ show: 'conversations.read', pause: 'conversations.update', resume: 'conversations.update' })
  before_action :load_conversation
  rescue_from VetorialAgent::Configuration::Conflict do
    render json: { success: false, error: { code: 'conversation_conflict', message: 'A conversa mudou ou tem responsável. Atualize a página.' } }, status: :conflict
  end

  # Sem implantação Vetorial: agente nativo da caixa, pela etiqueta ia-desativada (AgentBots::ConversationAiSwitch).
  def show
    return render(json: { success: true, data: @native.data }) if @native

    state = VetorialAgent::State.find_by(conversation: @conversation)
    eligible = @deployment.eligible?(@conversation)
    render json: { success: true, data: { version: state&.version || 0, paused: state&.paused || false,
      reason: state&.reason, eligible: eligible, mode: @deployment.payload.dig('activation', 'atendimento'),
      health: VetorialAgent::ProfileView.health(@deployment), revision: @deployment.payload['revision'] } }
  end

  def pause
    control('pause')
  end

  def resume
    control('resume')
  end

  private

  def load_conversation
    @conversation = Conversation.where(inbox_id: Current.user.assigned_inboxes.select(:id)).find(params[:conversation_id])
    @deployment = VetorialAgent::Deployment.for_conversation(@conversation)
    return if @deployment

    raise ActiveRecord::RecordNotFound unless AgentBots::ConversationAiSwitch.available?(@conversation)

    @native = AgentBots::ConversationAiSwitch.new(@conversation)
  end

  def control(action)
    clear = params[:clear_assignee] == true
    return head :forbidden if clear && !has_user_permission?(Current.user.id, 'conversations.update')
    if @native
      data = action == 'pause' ? @native.pause!(Current.user) : @native.resume!(Current.user, clear_assignee: clear)
      return render(json: { success: true, data: data })
    end

    data = VetorialAgent::ConversationControl.call(@conversation, action: action, version: params.require(:version), actor_id: Current.user.id, clear_assignee: clear)
    render json: { success: true, data: data }
  end
end
