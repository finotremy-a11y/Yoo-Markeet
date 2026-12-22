class BillingAccountingPeriod < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_issuer
end
