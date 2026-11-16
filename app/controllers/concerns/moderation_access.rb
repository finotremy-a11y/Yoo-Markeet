module ModerationAccess
  private
    def moderation_access_reason
      access = session[:moderation_admin_access]
      return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id

      access["reason"]
    end

    def grant_moderation_access
      reason = params[:access_reason].to_s.strip
      return false if reason.blank? || reason.length > 500

      session[:moderation_admin_access] = { "reason" => reason, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id }
      true
    end

    def log_moderation_access!(record)
      reason = moderation_access_reason
      raise Pundit::NotAuthorizedError unless reason

      PlatformAdminAccessLog.record_access!(actor: Current.user, subject: record, reason: reason)
    end
end
