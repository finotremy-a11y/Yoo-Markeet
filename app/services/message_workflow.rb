class MessageWorkflow
  class InvalidAction < StandardError; end
  class LimitExceeded < InvalidAction; end

  def self.publish!(actor:, conversation:, body:, idempotency_key:, uploads: [], access_reason: nil, shop_sender_first_name: nil)
    Message.transaction do
      ConversationWorkflow.lock_actor!(actor, conversation:)
      lock_context!(conversation)
      ConversationAccess.authorize!(actor:, conversation:, reason: access_reason)
      raise Pundit::NotAuthorizedError unless ConversationPolicy.new(actor, conversation).update?
      raise InvalidAction unless idempotency_key.is_a?(String) && idempotency_key.present? && idempotency_key.length <= 128

      signature = signature_for!(actor:, shop: conversation.shop,
        required: ConversationPolicy.new(actor, conversation).staff_shop_access?, value: shop_sender_first_name)
      existing = conversation.messages.find_by(author_id: actor.id, idempotency_key:)
      if existing
        raise InvalidAction unless existing.body == body && existing.shop_sender_first_name == signature && uploads.empty?

        next existing
      end
      count = Message.where(author: actor, conversation_id: Conversation.where(
        scope_kind: conversation.scope_kind, shop_id: conversation.shop_id, group_id: conversation.group_id).select(:id))
        .where("created_at > ?", Time.current - CommunicationLimits.message_window.seconds).count
      raise LimitExceeded if count >= CommunicationLimits.message_limit

      message = conversation.messages.create!(author: actor, body:, idempotency_key:, order_id: conversation.order_id,
        shop_sender_first_name: signature, status: uploads.any? ? "pending_scan" : "published",
        published_at: uploads.empty? ? Time.current : nil)
      if uploads.any?
        MessageAttachmentUpload.call(message:, uploads:)
      else
        MessageNotification.record!(message)
      end
      message
    end
  end

  def self.complete_scan!(message_id:)
    reference = Message.find_by(id: message_id)
    return unless reference

    Message.transaction do
      actor = User.lock("FOR NO KEY UPDATE").find(reference.author_id)
      conversation = reference.conversation
      lock_context!(conversation)
      message = Message.lock.find_by(id: message_id)
      return unless message && message.status == "pending_scan"
      return unless message.message_attachments.exists? && message.message_attachments.all?(&:clean?)

      policy = ConversationPolicy.new(actor, conversation)
      signature_authorized = message.shop_sender_first_name.nil? || policy.staff_shop_access?
      if signature_authorized && (actor.active? || actor.moderation_review_conversation?(conversation)) && policy.update?
        message.update!(status: "published", published_at: Time.current)
        MessageNotification.record!(message)
      else
        message.update!(status: "awaiting_text_confirmation")
        MessageNotification.record_attachment_failure!(message) if signature_authorized
      end
    end
  end

  def self.confirm_text_only!(actor:, message:, access_reason: nil)
    Message.transaction do
      ConversationWorkflow.lock_actor!(actor, conversation: message.conversation)
      lock_context!(message.conversation)
      message.lock!
      ConversationAccess.authorize!(actor:, conversation: message.conversation, reason: access_reason)
      raise Pundit::NotAuthorizedError unless message.author_id == actor.id &&
        ConversationPolicy.new(actor, message.conversation).update? &&
        (message.shop_sender_first_name.nil? || ConversationPolicy.new(actor, message.conversation).staff_shop_access?)
      next message if message.status == "published" && message.message_attachments.empty?
      raise InvalidAction unless message.status.in?(%w[awaiting_text_confirmation attachment_failed])

      MessageAttachment.drop_all!(message:)
      message.update!(status: "published", published_at: Time.current)
      MessageNotification.record!(message)
      message
    end
  end

  def self.lock_context!(conversation)
    if conversation.shop_id
      Shop.lock.find(conversation.shop_id)
      ActsAsTenant.with_tenant(conversation.shop) { Group.lock.find(conversation.group_id) } if conversation.group_id
    end
    conversation.lock!
  end

  def self.signature_for!(actor:, shop:, required:, value:)
    return nil unless required

    raise InvalidAction unless shop && actor && value.is_a?(String)
    signature = value.strip
    raise InvalidAction if signature.blank? || signature.length > 80

    signature
  end
end
