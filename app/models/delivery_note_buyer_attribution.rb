class DeliveryNoteBuyerAttribution < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :delivery_note
  belongs_to :user
end
