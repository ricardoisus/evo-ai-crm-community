# frozen_string_literal: true

module DashboardHelpers
  # Conversa mínima numa caixa WhatsApp sintética; `source` :live ou :imported.
  def build_conversation(source: :live, created_at: Time.current, **attrs)
    @dash_inbox ||= Inbox.create!(
      name: "Dash #{SecureRandom.hex(3)}",
      channel: Channel::Api.create!,
      enable_auto_assignment: false
    )
    contact = Contact.new(name: "Contato #{SecureRandom.hex(3)}", phone_number: "+1555#{SecureRandom.random_number(10**7).to_s.rjust(7, '0')}")
    contact.passive_observation = true
    contact.skip_default_pipeline_assignment = true
    contact.save!
    ci = ContactInbox.create!(inbox: @dash_inbox, contact: contact, source_id: SecureRandom.hex(6))
    conversation = Conversation.create!({ inbox: @dash_inbox, contact: contact, contact_inbox: ci, source: source, status: :open }.merge(attrs))
    conversation.update_columns(created_at: created_at)
    conversation
  end

  # Horário local de São Paulo -> TimeWithZone.
  def sp_time(string)
    ActiveSupport::TimeZone[Dashboard::Zone::NAME].parse(string)
  end

  def dashboard_filters(params = {})
    Dashboard::FiltersBuilder.new(params: ActionController::Parameters.new(params))
  end
end

RSpec.configure { |c| c.include DashboardHelpers }
