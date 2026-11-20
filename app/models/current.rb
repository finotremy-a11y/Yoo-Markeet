class Current < ActiveSupport::CurrentAttributes
  attribute :session
  attribute :shop_access
  delegate :user, to: :session, allow_nil: true
end
