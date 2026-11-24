# Collaborator invitations, acceptance, rights changes and revocation (bloc 13, increment 2).
# Every operation runs in one transaction that locks, in this order: the acting account, the shop, then
# the memberships involved by increasing id. Rights are rebuilt after locking, so a concurrent revocation
# always wins. Delegation follows section 3 bis through ShopAccess#may_invite? and #may_change_staff?.
# The clear invitation token only exists in memory and in the e-mail: never in the database, a job or a log.
class ShopStaffWorkflow
  class InvalidAction < StandardError; end

  INVITATION_TTL = RetentionPolicy.for("shop_staff_invitations").duration_hours.hours

  def self.accept!(actor:, token:)
    invitation = ActsAsTenant.without_tenant do
      ShopStaffInvitation.find_by(token_digest: ShopStaffInvitation.digest(token))
    end
    raise InvalidAction unless invitation

    new(actor:, shop: invitation.shop).accept!(invitation.id)
  end

  # Called by AccountClosure while it holds the lock on the closing account.
  def self.revoke_for_closed_account!(user)
    shop_ids = ActsAsTenant.without_tenant { ShopStaffMembership.active.where(user_id: user.id).pluck(:shop_id) }
    Shop.where(id: shop_ids).order(:id).each do |shop|
      ActsAsTenant.with_tenant(shop) do
        shop.lock!
        membership = ShopStaffMembership.lock.find_by(user_id: user.id, status: "active")
        new(actor: user, shop:).send(:revoke_membership!, membership) if membership
      end
    end
  end

  def initialize(actor:, shop:)
    @actor = actor
    @shop = shop
  end

  def invite!(email:, permissions:)
    keys = normalize_keys(permissions)
    invitation = token = nil
    locked(:manage_staff) do |access|
      raise Pundit::NotAuthorizedError unless access&.may_invite?(keys)
      raise InvalidAction if @shop.closed_at

      address = email.to_s.strip.downcase
      raise InvalidAction if address == @shop.user.email_address
      raise InvalidAction if ShopStaffMembership.active.joins(:user).exists?(users: { email_address: address })
      raise InvalidAction if ShopStaffInvitation.pending.where(recipient_email: address).where("expires_at > ?", Time.current).exists?

      token = SecureRandom.urlsafe_base64(32)
      issued_at = Time.current
      invitation = ShopStaffInvitation.create!(
        invited_by: @actor, recipient_email: address, permissions: keys,
        token_digest: ShopStaffInvitation.digest(token), invitation_reference: SecureRandom.uuid,
        created_at: issued_at, expires_at: issued_at + INVITATION_TTL
      )
      (keys.presence || [ nil ]).each { |key| record!("invited", invitation:, permission: key) }
    end
    ShopStaffMailer.invitation(invitation, token).deliver_now
    invitation
  rescue StandardError
    cancel_undelivered(invitation) if invitation&.persisted?
    raise
  end

  def revoke_invitation!(invitation_id)
    locked(:manage_staff) do |access|
      raise Pundit::NotAuthorizedError unless access&.allows?(:staff)

      invitation = ShopStaffInvitation.lock.find(invitation_id)
      raise Pundit::NotAuthorizedError unless access.may_invite?(invitation.permissions)
      raise InvalidAction unless invitation.pending?

      invitation.update!(revoked_at: Time.current)
      record!("invitation_revoked", invitation:)
    end
  end

  def accept!(invitation_id)
    require_actor!(:accept_invitation)
    ActsAsTenant.with_tenant(@shop) do
      ShopStaffMembership.transaction do
        lock_actor_and_shop!(:accept_invitation)
        invitation = ShopStaffInvitation.lock.find(invitation_id)
        raise InvalidAction unless invitation.usable? && @shop.closed_at.nil?
        raise Pundit::NotAuthorizedError unless invitation.recipient_email == @actor.email_address
        raise InvalidAction if @shop.user_id == @actor.id

        issuer = User.find(invitation.invited_by_id)
        memberships = ShopStaffMembership.where(user_id: [ issuer.id, @actor.id ].uniq).order(:id).lock.to_a
        issuer_access = ShopAccess.for(user: issuer, shop: @shop) if issuer.active?
        raise InvalidAction unless issuer_access&.may_invite?(invitation.permissions)

        membership = memberships.find { _1.user_id == @actor.id }
        raise InvalidAction if membership&.active?

        now = Time.current
        if membership
          membership.update!(status: "active", accepted_at: now, revoked_at: nil, revoked_by: nil)
        else
          membership = ShopStaffMembership.create!(user: @actor, accepted_at: now)
        end
        invitation.update!(accepted_at: now)
        record!("accepted", invitation:, membership:)
        ordered(invitation.permissions).each { grant!(membership, _1, granted_by: issuer, invitation:) }
        membership
      end
    end
  end

  def update_permissions!(membership_id, permissions)
    keys = normalize_keys(permissions)
    locked(:manage_staff, membership_id) do |access, target|
      raise Pundit::NotAuthorizedError unless access&.may_change_staff?(target, to: keys)
      raise InvalidAction unless target.active? && @shop.closed_at.nil?

      current = target.permission_keys
      ordered(current - keys).reverse_each { withdraw!(target, _1) }
      ordered(keys - current).each { grant!(target, _1, granted_by: @actor) }
      target
    end
  end

  def revoke!(membership_id)
    locked(:manage_staff, membership_id) do |access, target|
      raise Pundit::NotAuthorizedError unless access&.may_change_staff?(target, to: [])
      raise InvalidAction unless target.active?

      revoke_membership!(target)
    end
  end

  private
    def require_actor!(action)
      raise Pundit::NotAuthorizedError unless @actor&.may_perform?(action) && Current.session&.user_id == @actor.id
    end

    def lock_actor_and_shop!(action)
      @actor.lock!("FOR NO KEY UPDATE")
      raise Pundit::NotAuthorizedError unless @actor.may_perform?(action)

      ShopSelection.lock_current_context!(user: @actor)
      @shop.lock!
    end

    def locked(action, target_id = nil)
      require_actor!(action)
      ActsAsTenant.with_tenant(@shop) do
        ShopStaffMembership.transaction do
          lock_actor_and_shop!(action)
          own_id = ShopStaffMembership.where(user_id: @actor.id).pick(:id)
          memberships = ShopStaffMembership.where(id: [ own_id, target_id ].compact.uniq).order(:id).lock.to_a
          target = target_id && (memberships.find { _1.id.to_s == target_id.to_s } || raise(ActiveRecord::RecordNotFound))
          yield ShopAccess.for(user: @actor, shop: @shop), target
        end
      end
    end

    def revoke_membership!(membership)
      ordered(membership.permission_keys).reverse_each { withdraw!(membership, _1) }
      membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @actor)
      record!("revoked", membership:)
      membership
    end

    def grant!(membership, key, granted_by:, invitation: nil)
      membership.permissions.create!(permission: key, granted_by:, granted_at: Time.current)
      record!("granted", membership:, permission: key, actor: granted_by, invitation:)
    end

    def withdraw!(membership, key)
      membership.permissions.where(permission: key).delete_all
      if key == "communications"
        reason = @actor.id == membership.user_id ? "account_closed" : "permission_withdrawn"
        CommunicationDeliveryControl.pause_for!(shop: @shop, author: membership.user, reason:, actor: @actor)
      end
      record!("withdrawn", membership:, permission: key)
    end

    def record!(action, membership: nil, invitation: nil, permission: nil, actor: @actor)
      ShopStaffEvent.create!(
        actor:, action:, permission:, shop_staff_membership: membership, subject_user: membership&.user,
        invitation_reference: invitation&.invitation_reference, occurred_at: Time.current
      )
    end

    def cancel_undelivered(invitation)
      ActsAsTenant.with_tenant(@shop) do
        ShopStaffInvitation.transaction do
          cancelled = ShopStaffInvitation.pending.where(id: invitation.id).update_all(revoked_at: Time.current)
          record!("invitation_revoked", invitation:) if cancelled == 1
        end
      end
    end

    def normalize_keys(values)
      keys = Array(values).map(&:to_s).compact_blank.uniq
      raise InvalidAction unless (keys - ShopStaffPermission::KEYS).empty?

      ordered(keys)
    end

    # Closed-list order puts every prerequisite (professional_customers) before what depends on it.
    def ordered(keys)
      ShopStaffPermission::KEYS & keys
    end
end
