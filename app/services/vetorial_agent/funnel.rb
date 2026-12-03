# Which sales funnel this person is in. Decided from CRM data, never by the model.
# The agent runtime owns the briefing of each funnel (what we did, what we offer);
# a new funnel is a new rule here plus a briefing file there.
class VetorialAgent::Funnel
  AMH = 'amh-social-selling'.freeze
  NONE = 'nenhum'.freeze
  KNOWN = [AMH].freeze
  MQL_RULE = 'MQL do Mautic%'.freeze
  # Same opening answer the Mautic MQL rule (amh-declared-v1) requires.
  QUALIFIED_PROFILE = 'Sou médico(a) e atendo regularmente'.freeze

  def initialize(contact, items)
    @contact = contact
    @items = items
  end

  def slug
    chosen = @items.sort_by(&:created_at).reverse.filter_map { |item| item.custom_fields.to_h['funil'].presence }.first
    return KNOWN.include?(chosen) ? chosen : nil if chosen

    AMH if amh_selected?
  end

  private

  # Selected = downloaded the AMH material and qualified by their own answers (MQL).
  def amh_selected?
    attributes = @contact.custom_attributes.to_h
    return true if attributes['origem_captacao'].to_s.start_with?('lp-amh') && attributes['perfil_declarado'].to_s.start_with?(QUALIFIED_PROFILE)

    # Cards created by the Mautic MQL rule carry no profile attributes.
    LeadAutomationRun.joins(:rule).where(contact_id: @contact.id)
                     .where('lead_automation_rules.name LIKE ?', MQL_RULE).where.not(deal_id: nil).exists?
  end
end
