# frozen_string_literal: true

# Deleting an inbox removes its conversations first; tracking rows must not stop
# the deletion halfway through.
class CascadeWhatsappTrackingWithInbox < ActiveRecord::Migration[7.1]
  TABLES = %i[whatsapp_tracking_destinations whatsapp_tracking_rules whatsapp_tracking_deliveries].freeze

  def change
    TABLES.each do |table|
      remove_foreign_key table, :inboxes
      add_foreign_key table, :inboxes, on_delete: :cascade
    end
    remove_foreign_key :whatsapp_tracking_receipts, :whatsapp_tracking_deliveries, column: :delivery_id
    add_foreign_key :whatsapp_tracking_receipts, :whatsapp_tracking_deliveries, column: :delivery_id, on_delete: :cascade
  end
end
