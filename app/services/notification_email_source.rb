class NotificationEmailSource
  FAMILIES = {
    "message" => "MessageNotification",
    "moderation" => "ModerationNotice",
    "service" => "ServiceNotificationEvent",
    "order" => "OrderNotification",
    "group" => "GroupNotification"
  }.freeze

  attr_reader :family

  def initialize(family)
    @family = family
    @model = FAMILIES.fetch(family).constantize
  end

  def uncertain
    @model.where(status_column => "unknown")
  end

  def attempts(record)
    record[status_column == :email_status ? :email_attempts : :attempts]
  end

  def error_code(record)
    record[scheduled? ? :last_email_error : :last_error_code]
  end

  def transition!(record, status)
    changes = { status_column => status, (scheduled? ? :last_email_error : :last_error_code) => nil }
    changes[:next_email_attempt_at] = nil if scheduled?
    changes[:email_delivered_at] = Time.current if status == "sent" && (family == "message" || scheduled?)
    changes[:sent_at] = Time.current if status == "sent" && family == "moderation"
    record.update!(changes)
  end

  def audit_attributes(record)
    shop_id = case family
    when "message" then record.message.conversation.shop_id
    when "moderation" then record.communication_moderation_event.group&.shop_id
    when "service" then record.product_inventory&.shop_id
    when "order", "group" then record.shop_id
    end
    { source_kind: family, source_id: record.id, shop_id:, @model.model_name.singular.to_sym => record }
  end

  def enqueue(record)
    case family
    when "message" then MessageNotificationEmailJob.perform_later(record.id)
    when "moderation" then ModerationNoticeEmailJob.perform_later(record.id)
    when "order" then OrderNotificationEmailJob.perform_later(record.shop_id, record.id)
    when "group" then GroupNotificationDispatchJob.perform_later(record.shop_id, record.id)
    when "service"
      if record.kind == "stock_low"
        StockLowNotificationJob.perform_later(record.product_inventory.shop_id, record.product_inventory_id, record.id)
      else
        ServiceNotificationEmailJob.perform_later(record.id)
      end
    end
  end

  private
    def scheduled?
      family.in?(%w[order group])
    end

    def status_column
      scheduled? || family == "service" ? :email_status : :status
    end
end
