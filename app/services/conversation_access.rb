class ConversationAccess
  def self.authorize!(actor:, conversation:, reason: nil)
    raise Pundit::NotAuthorizedError unless ConversationPolicy.new(actor, conversation).show?
    return unless actor.platform_admin?

    RetentionHold.authorize!(actor)
    raise Pundit::NotAuthorizedError if reason.to_s.strip.blank? || reason.to_s.length > 500

    PlatformAdminAccessLog.record_access!(actor:, subject: conversation, reason:)
  end
end
