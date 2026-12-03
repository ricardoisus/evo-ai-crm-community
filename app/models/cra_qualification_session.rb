# frozen_string_literal: true

class CraQualificationSession < ApplicationRecord
  belongs_to :conversation
  belongs_to :entry_message, class_name: 'Message', optional: true
end
