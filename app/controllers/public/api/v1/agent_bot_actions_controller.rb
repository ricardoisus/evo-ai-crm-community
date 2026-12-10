# frozen_string_literal: true

# Ações que o próprio agente de IA pede ao CRM por uma ferramenta HTTP (custom tool do processor).
# Autenticação: header X-API-Key = api_key do AgentBot ligado ao canal da conversa (a mesma chave que o CRM usa
# para falar com o processor). Sem usuário, sem token de conta.
#
# POST /public/api/v1/agent_bots/disable_ai  { "conversation_id": "<uuid>", "motivo": "texto curto" }
#   -> etiqueta ia-desativada (o canal passa a ignorá-la), nota privada, aviso no Evo, card no pipeline.
# POST /public/api/v1/agent_bots/social_lead { conversation_id, nome, instagram, segmento, whatsapp, email, nota }
#   -> cadastro do lead do Social Selling (SocialSelling::LeadHandoff): espera o e-mail até 5 min, envia ao n8n/Clint,
#      card em Ganho e IA desligada. A resposta diz ao agente o que falar em seguida.
class Public::Api::V1::AgentBotActionsController < PublicController
  before_action :load_conversation_and_bot

  def disable_ai
    result = AgentBots::FailureWatchService.new(conversation: @conversation, agent_bot: @agent_bot)
                                           .disable_by_agent!(params[:motivo].presence || params[:reason])
    render json: { success: true, result: result }
  end

  def social_lead
    render json: SocialSelling::LeadHandoff.new(@conversation, @agent_bot)
                                           .register!(params.permit(*SocialSelling::LeadHandoff::FIELDS).to_h)
  end

  private

  def load_conversation_and_bot
    key = request.headers['X-API-Key'].to_s
    @conversation = Conversation.find_by(id: params[:conversation_id].to_s)
    @agent_bot = @conversation&.inbox&.agent_bot_inbox&.agent_bot
    return if key.present? && @agent_bot&.api_key.present? && ActiveSupport::SecurityUtils.secure_compare(key, @agent_bot.api_key.to_s)

    render json: { success: false, error: 'unauthorized' }, status: :unauthorized
  end
end
