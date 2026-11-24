class Current < ActiveSupport::CurrentAttributes
  attribute :session
  attribute :shop_access
  attribute :shop_context_snapshot
  delegate :user, to: :session, allow_nil: true
end
