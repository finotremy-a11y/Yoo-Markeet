module Seller
  class StaffEventsController < BaseController
    def index
      ActsAsTenant.with_tenant(Current.shop_access.shop) do
        @pagy, @events = pagy(:offset,
          policy_scope(ShopStaffEvent).includes(:actor, :subject_user).order(occurred_at: :desc, id: :desc))
      end
    end
  end
end
