class SellerExportContext
  def self.with(shop:, actor:, enabled:, policy:)
    unless enabled && actor&.active? && Current.session&.user_id == actor.id &&
        ActsAsTenant.current_tenant&.id == shop.id
      raise Pundit::NotAuthorizedError
    end

    ApplicationRecord.transaction(requires_new: true) do
      actor.lock!("FOR NO KEY UPDATE")
      session = Session.lock.find_by(id: Current.session.id, user_id: actor.id)
      raise Pundit::NotAuthorizedError unless actor.active? && session&.resume!

      ShopSelection.verify_locked_context!(session)
      Current.session = session
      shop.lock!
      Current.shop_access = ShopAccess.resolve(user: actor)
      raise Pundit::NotAuthorizedError unless policy.new(actor, shop).create?

      yield
    end
  end

  def self.permission_snapshot(access, domain)
    return {} if access.owner?

    access.membership.permissions.where(permission: [ domain, "exports" ]).pluck(:permission, :id).to_h
  end

  def self.same_permissions?(export, access, domain)
    return export.membership_id.nil? if access.owner?

    snapshot = permission_snapshot(access, domain)
    export.membership_id == access.membership.id &&
      export.public_send("#{domain}_permission_id") == snapshot[domain] &&
      export.exports_permission_id == snapshot["exports"]
  end
end
