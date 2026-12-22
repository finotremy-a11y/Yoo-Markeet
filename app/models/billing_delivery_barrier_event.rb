class BillingDeliveryBarrierEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_email_delivery
end
