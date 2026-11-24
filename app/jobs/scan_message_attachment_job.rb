class ScanMessageAttachmentJob < ApplicationJob
  queue_as :default

  def perform(attachment_id)
    attachment = MessageAttachment.includes(:blob, message: [ :author, :conversation ]).find_by(id: attachment_id)
    return unless attachment&.scan_status == "pending" && attachment.blob

    blob_id = attachment.blob_id
    result = begin
      ClamAvDocumentScanner.scan(attachment.blob)
    rescue StandardError => error
      Rails.logger.error("Message attachment scan failed attachment_id=#{attachment.id} error_class=#{error.class.name}")
      :scanner_error
    end

    message_id = attachment.message_id
    completed_clean_scan = false

    Message.transaction do
      reference = Message.includes(:conversation).find_by(id: message_id)
      next unless reference

      User.lock("FOR NO KEY UPDATE").find(reference.author_id)
      MessageWorkflow.lock_context!(reference.conversation)
      message = Message.includes(:author).lock.find_by(id: message_id)
      next unless message
      current_attachment = MessageAttachment.lock.find_by(id: attachment_id)
      next unless current_attachment&.scan_status == "pending" && current_attachment.blob_id == blob_id

      policy = ConversationPolicy.new(message.author, message.conversation)
      signature_authorized = message.shop_sender_first_name.nil? || policy.staff_shop_access?
      actor_can_still_send = (message.author.active? || message.author.moderation_review_conversation?(message.conversation)) &&
        policy.update? && signature_authorized
      if result == :clean && message.status == "pending_scan" && actor_can_still_send
        current_attachment.update!(scan_status: "clean", scanned_at: Time.current)
        completed_clean_scan = true
      else
        current_attachment.update!(scan_status: "rejected", blob: nil, scanned_at: Time.current)
        if message.status == "pending_scan"
          message.update!(status: "awaiting_text_confirmation")
          MessageNotification.record_attachment_failure!(message) if signature_authorized
        end
      end
    end

    MessageWorkflow.complete_scan!(message_id:) if completed_clean_scan
  end
end
