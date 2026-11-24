class MessageRetention
  def self.call(at: Time.current)
    purged = held = 0
    Message.where.not(published_at: nil).or(Message.where(status: "hidden"))
      .or(Message.where.not(shop_sender_first_name: nil)).find_each do |reference|
      Message.transaction do
        conversation = reference.conversation
        MessageWorkflow.lock_context!(conversation)
        message = Message.lock.find_by(id: reference.id)
        next unless message

        deadline = deadline_for(message)
        next unless deadline && deadline <= at

        order = ActsAsTenant.with_tenant(conversation.shop) { message.order } if conversation.shop
        sources = [ message, conversation, order ].compact
        case_open = MessageReport.exists?(message_id: message.id) ||
          CommunicationModerationEvent.exists?(message_id: message.id, anonymized_at: nil) ||
          ModerationReviewRequest.exists?(conversation_id: conversation.id)
        if case_open || sources.any? { |source| RetentionHold.active.exists?(record_type: source.class.name, record_id: source.id) }
          held += 1
        else
          MessageNotification.where(message_id: message.id).delete_all
          message.destroy!
          conversation.destroy! unless conversation.messages.exists?
          purged += 1
        end
      end
    end
    [ purged, held ]
  end

  def self.deadline_for(message)
    conversation = message.conversation
    if conversation.scope_kind == "support"
      conversation.closed_at&.+(RetentionPolicy.for("support_messages").duration_months.months)
    elsif message.order_id
      ActsAsTenant.with_tenant(conversation.shop) do
        order = message.order
        action = { "delivered" => "deliver", "refused" => "refuse", "cancelled" => "accept_cancellation" }[order.status]
        return unless action

        at = OrderEvent.where(order_id: order.id, shop_id: order.shop_id, action:).maximum(:created_at)
        at&.+(RetentionPolicy.for("conversations").duration_months.months)
      end
    else
      message.created_at + RetentionPolicy.for("unlinked_messages").duration_months.months
    end
  end
end
