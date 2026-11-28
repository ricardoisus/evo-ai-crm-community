# frozen_string_literal: true

# What produced each delivery, so the history can be compared with the legacy.
class AddContextToWhatsappTrackingDeliveries < ActiveRecord::Migration[7.1]
  def change
    change_table :whatsapp_tracking_deliveries, bulk: true do |t|
      t.uuid :rule_id
      t.string :rule_name, limit: 120
      t.string :rule_trigger, limit: 30
      t.uuid :stage_id
    end
  end
end
