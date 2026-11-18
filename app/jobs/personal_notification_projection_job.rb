class PersonalNotificationProjectionJob < ApplicationJob
  SOURCE_COLUMNS = {
    "order_notification" => :order_notification_id,
    "group_notification" => :group_notification_id,
    "service_notification_event" => :service_notification_event_id,
    "security_event" => :security_event_id
  }.freeze

  queue_as :default

  def perform
    ActsAsTenant.without_tenant do
      unprojected(OrderNotification, "order_notification").where.not(recipient_id: nil).includes(:recipient).find_each do |source|
        project(source, "order_notification", PersonalNotification.order_kind(source), source.recipient)
      end
      unprojected(GroupNotification, "group_notification").includes(:recipient).find_each do |source|
        project(source, "group_notification", "group", source.recipient)
      end
      MessageNotification.where(app_status: "pending").includes(:recipient, message: :conversation).find_each do |source|
        source.project_app!
      end
      unprojected(ServiceNotificationEvent, "service_notification_event").includes(:user).find_each do |source|
        project(source, "service_notification_event", source.notification_kind, source.user)
      end
      unprojected(SecurityEvent, "security_event").where.not(subject_user_id: nil).find_each do |source|
        project(source, "security_event", "security", User.find_by(id: source.subject_user_id))
      end
    end
  end

  private
    def unprojected(model, prefix)
      column = SOURCE_COLUMNS.fetch(prefix)
      model.where.not(id: PersonalNotification.where.not(column => nil).select(column))
    end

    def project(source, prefix, kind, user)
      return unless user
      PersonalNotification.record!(user:, kind:, source_key: "#{prefix}:#{source.id}")
    end
end
