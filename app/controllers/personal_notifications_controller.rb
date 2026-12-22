class PersonalNotificationsController < ApplicationController
  around_action :without_tenant

  def index
    notifications = policy_scope(PersonalNotification)
      .includes(:order_notification, :group_notification,
        { service_notification_event: { billing_incident: [ :shop,
          { billing_email_delivery: [ :billing_email_delivery_events, :billing_local_simulation ] } ] } },
        :security_event, :moderation_event, message_notification: :message,
        communication_recipient: :communication)
      .order(created_at: :desc, id: :desc)
    notifications = notifications.unread if params[:unread] == "1"
    @pagy, @notifications = pagy(:offset, notifications)
    message_ids = @notifications.filter_map { |notice| notice.message_notification&.message_id }
    @readable_notification_message_ids = policy_scope(Message).where(id: message_ids).pluck(:id)
    response.headers["Cache-Control"] = "private, no-store"
  end

  def update
    notification = policy_scope(PersonalNotification).find(params[:id])
    authorize notification
    notification.mark_read!
    redirect_to personal_notifications_path, notice: t("personal_notifications.marked_read")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
