class OrderNotificationsController < ApplicationController
  around_action :without_tenant

  def index
    notifications = policy_scope(OrderNotification).includes(:order_event).order(created_at: :desc, id: :desc)
    @pagy, @notifications = pagy(:offset, notifications)
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
