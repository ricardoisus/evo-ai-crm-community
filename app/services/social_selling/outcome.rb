# Desfecho de uma conversa que já respondeu (porta de ciclo.desfecho): ganho / perdido / andamento.
class SocialSelling::Outcome
  PHONE = /\(?\d{2}\)?\s?9?\d{4}[-\s]?\d{4}/
  PROMPT = 'Conversa de Direct da Incon (assessoria para marcas que vendem com revendedoras). Classifique o desfecho: ' \
           'ganho = a pessoa passou WhatsApp/telefone ou aceitou falar com o time comercial; perdido = recusou, disse que ' \
           'não tem interesse, não vende e não quer vender, ou é cliente final; andamento = ainda em conversa. Responda só a palavra.'.freeze

  def initialize(setting)
    @setting = setting
  end

  def call(conversation)
    lines = conversation.messages.where(private: false, message_type: %i[incoming outgoing]).reorder(:created_at).last(30).filter_map do |m|
      text = ActionView::Base.full_sanitizer.sanitize(m.content.to_s).strip
      next if text.blank?

      "#{m.incoming? ? 'Pessoa' : 'Incon'}: #{text}"
    end
    return 'ganho' if lines.any? { |l| l.start_with?('Pessoa') && l.match?(PHONE) }
    return 'andamento' if lines.empty?

    out = SocialSelling::Llm.new(@setting).chat([{ role: 'system', content: PROMPT }, { role: 'user', content: lines.join("\n") }]).downcase
    %w[ganho perdido].include?(out) ? out : 'andamento'
  rescue SocialSelling::Llm::Error
    'andamento'
  end
end
