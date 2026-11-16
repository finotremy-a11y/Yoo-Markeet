class OrderActorLock
  def self.call(actor:, capability: :order)
    tenant = ActsAsTenant.current_tenant
    raise Pundit::NotAuthorizedError unless actor&.id && tenant && Current.session&.user_id == actor.id

    # Serialize account changes without blocking foreign-key references from another shop operation.
    user = User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
    session = Session.lock.find_by(id: Current.session.id, user_id: user&.id)
    now = Time.current
    valid = session && if user&.platform_admin?
      session.created_at > now - Session::ADMIN_MAX_AGE &&
        (session.last_activity_at || session.created_at) > now - Session::ADMIN_IDLE_TIMEOUT &&
        session.mfa_verified_at.present?
                       else
      session.created_at > now - Session::ORDINARY_MAX_AGE
                       end
    raise Pundit::NotAuthorizedError unless valid && user&.may_perform?(capability)

    [ user, session ]
  end
end
