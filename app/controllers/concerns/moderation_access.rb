module ModerationAccess
  private
    def moderation_access_reason
      access = session[:moderation_admin_access]
      return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id
      generation = access["generation"]
      return unless generation.is_a?(Integer) && generation.positive?
      return unless Session.uncached {
        Session.exists?(id: Current.session.id, user_id: Current.session.user_id,
          admin_moderation_generation: generation)
      }

      access["reason"]
    end

    def grant_moderation_access
      reason = params[:access_reason].to_s.strip
      return false if reason.blank? || reason.length > 500

      generation = User.transaction do
        actor = User.lock("FOR NO KEY UPDATE").find(Current.user.id)
        current_session = Session.lock.find_by!(id: Current.session.id, user_id: actor.id)
        Current.set(session: current_session) { RetentionHold.authorize!(actor) }
        generation = current_session.admin_moderation_generation + 1
        current_session.update!(admin_moderation_generation: generation)
        Current.session = current_session
        generation
      end
      access = { "reason" => reason, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id }
      access["generation"] = generation
      session[:moderation_admin_access] = access
      true
    end

    def log_moderation_access!(record)
      reason = moderation_access_reason
      raise Pundit::NotAuthorizedError unless reason

      PlatformAdminAccessLog.record_access!(actor: Current.user, subject: record, reason: reason)
    end
end
