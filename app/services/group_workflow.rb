class GroupWorkflow
  class InvalidAction < StandardError; end
  class LimitExceeded < StandardError; end

  INVITATION_TTL = RetentionPolicy.for("group_invitations").duration_hours.hours
  MEMBER_INVITATION_LIMIT = 5

  def self.request!(actor:, shop:, attributes:)
    new(actor, shop).request!(attributes)
  end

  def self.create!(actor:, shop:, name:, invitation_email:, consent_attributes:)
    new(actor, shop).create!(name:, invitation_email:, consent_attributes:)
  end

  def self.decide_request!(actor:, request:, decision:, reason: nil, invitation_email: nil, consent_attributes: nil)
    shop = ActsAsTenant.without_tenant { Shop.find(request.shop_id) }
    new(actor, shop).decide_request!(request, decision:, reason:, invitation_email:, consent_attributes:)
  end

  def self.invite!(actor:, group:, email:, role:, consent_attributes: nil)
    new(actor, group.shop).invite!(group, email:, role:, consent_attributes:)
  end

  def self.accept_invitation!(actor:, token:)
    invitation = ActsAsTenant.without_tenant do
      GroupInvitation.find_by(token_digest: token_digest(token))
    end
    raise ActiveRecord::RecordNotFound unless invitation

    new(actor, invitation.shop).accept_invitation!(invitation)
  end

  def self.revoke_invitation!(actor:, invitation:)
    new(actor, invitation.shop).revoke_invitation!(invitation)
  end

  def self.leave!(actor:, membership:)
    new(actor, membership.shop).leave!(membership)
  end

  def self.remove_member!(actor:, membership:, reason:)
    new(actor, membership.shop).remove_member!(membership, reason:)
  end

  def self.suspend_administrator!(actor:, membership:, reason:)
    new(actor, membership.shop).suspend_administrator!(membership, reason:)
  end

  def self.update_group!(actor:, group:, attributes:)
    new(actor, group.shop).update_group!(group, attributes:)
  end

  def initialize(actor, shop)
    @actor = actor
    @shop = shop
  end

  def request!(attributes)
    require_verified_actor!(:administer_group)
    result = nil
    ActsAsTenant.with_tenant(@shop) do
      GroupRequest.transaction do
        lock_actor_and_shop!
        result = GroupRequest.create!(
          shop: @shop, requested_by: @actor,
          representative_name: attributes.fetch(:representative_name),
          representative_role: attributes.fetch(:representative_role),
          group_name: attributes.fetch(:group_name)
        )
      end
    end
    result
  end

  def create!(name:, invitation_email:, consent_attributes:)
    require_seller!
    invitation = group = nil
    token = nil
    ActsAsTenant.with_tenant(@shop) do
      Group.transaction do
        lock_actor_and_shop!
        group = Group.create!(shop: @shop, name:, status: "forming")
        consent = create_consent!(group, invitation_email, consent_attributes, role: "primary")
        invitation, token = create_invitation!(group, invitation_email, "primary", consent)
        record_event!(group, "created", changes: { "status" => [ nil, "forming" ], "name" => [ nil, name ] })
      end
    end
    deliver_invitation!(invitation, token)
    group
  rescue StandardError
    revoke_after_delivery_failure(invitation) if invitation&.persisted?
    raise
  end

  def decide_request!(request, decision:, reason:, invitation_email:, consent_attributes:)
    require_seller!
    raise InvalidAction unless decision.in?(%w[accepted refused])

    group = invitation = token = nil
    ActsAsTenant.with_tenant(@shop) do
      GroupRequest.transaction do
        lock_actor_and_shop!
        request.lock!
        raise ActiveRecord::RecordNotFound unless request.shop_id == @shop.id
        raise InvalidAction unless request.status == "pending"

        if decision == "accepted"
          raise InvalidAction if invitation_email.blank? || consent_attributes.blank?

          group = Group.create!(shop: @shop, name: request.group_name, status: "forming")
          consent = create_consent!(group, invitation_email, consent_attributes, role: "primary")
          invitation, token = create_invitation!(group, invitation_email, "primary", consent)
          request.update!(
            status: decision, decided_by: @actor, decided_at: Time.current,
            decision_reason: reason, group:
          )
          record_event!(group, "created_from_request", changes: { "request_id" => request.id })
        else
          request.update!(
            status: decision, decided_by: @actor, decided_at: Time.current,
            decision_reason: reason
          )
        end
      end
    end
    deliver_invitation!(invitation, token) if invitation
    { request:, group: }
  rescue StandardError
    revoke_after_delivery_failure(invitation) if invitation&.persisted?
    raise
  end

  def invite!(group, email:, role:, consent_attributes:)
    require_verified_actor!(:administer_group)
    raise InvalidAction unless role.in?(%w[member primary deputy])

    invitation = token = nil
    ActsAsTenant.with_tenant(@shop) do
      Group.transaction do
        lock_actor_and_shop!
        group.lock!
        raise ActiveRecord::RecordNotFound unless group.shop_id == @shop.id
        authorize_inviter!(group, role)
        if role == "deputy" && group.group_memberships.exists?(role: "deputy", status: "active")
          raise InvalidAction
        end
        enforce_member_invitation_limits!(group, email) if role == "member"
        consent = if seller_invitation_for_role?(role)
          create_consent!(group, email, consent_attributes, role:)
        end
        invitation, token = create_invitation!(group, email, role, consent)
        record_event!(group, "invitation_sent", actor: @actor,
          changes: { "role" => role })
      end
    end
    deliver_invitation!(invitation, token)
    invitation
  rescue StandardError
    revoke_after_delivery_failure(invitation) if invitation&.persisted?
    raise
  end

  def accept_invitation!(invitation)
    require_verified_actor!(:accept_invitation)
    raise Pundit::NotAuthorizedError unless Current.session&.user_id == @actor.id

    ActsAsTenant.with_tenant(@shop) do
      Group.transaction do
        lock_actor_and_shop!
        require_verified_actor!(:accept_invitation)
        group = Group.lock.find_by!(id: invitation.group_id, shop_id: @shop.id)
        invitation.lock!
        raise InvalidAction unless invitation.group_id == group.id && invitation.usable?
        raise Pundit::NotAuthorizedError unless invitation.recipient_email == @actor.email_address

        existing = group.group_memberships.find_by(user_id: @actor.id)
        if existing && !eligible_existing_membership?(existing, invitation.role)
          raise InvalidAction
        end
        raise InvalidAction if group.status.in?(%w[suspended closed])

        previous_primary = group.group_memberships.find_by(role: "primary")
        if invitation.role == "primary" && previous_primary
          raise InvalidAction unless group.status == "active"
          previous_primary.update!(role: "member")
        end

        previous_role = existing&.role
        membership = existing || group.group_memberships.build(shop: @shop, user: @actor, joined_at: Time.current)
        membership.joined_at = Time.current if existing && existing.status != "active"
        membership.update!(role: invitation.role, status: "active", left_at: nil, departure_reason: nil,
          suspended_at: nil, suspension_reason: nil)
        group.update!(status: "active") if invitation.role == "primary" && group.status == "forming"
        invitation.update!(accepted_at: Time.current)
        event = record_event!(group, "invitation_accepted", actor: @actor, changes: {
          "membership_role" => [ previous_role, invitation.role ],
          "replaced_primary_user_id" => previous_primary&.user_id
        })
        kind = if invitation.role == "primary" && previous_primary
          "primary_replaced"
        elsif invitation.role == "deputy"
          "deputy"
        else
          "member_joined"
        end
        notify!(group, event, acceptance_recipients(group, invitation.role, previous_primary), kind)
      end
    end
    enqueue_notifications
    true
  end

  def revoke_invitation!(invitation)
    require_verified_actor!(:administer_group)
    ActsAsTenant.with_tenant(@shop) do
      Group.transaction do
        lock_actor_and_shop!
        group = Group.lock.find_by!(id: invitation.group_id, shop_id: @shop.id)
        invitation.lock!
        allowed = (@actor.seller? && @actor.shop&.id == @shop.id) ||
          group.group_memberships.exists?(user_id: @actor.id, role: %w[primary deputy], status: "active")
        raise Pundit::NotAuthorizedError unless allowed
        raise InvalidAction unless invitation.accepted_at.nil? && invitation.revoked_at.nil?

        invitation.update!(revoked_at: Time.current)
        record_event!(group, "invitation_revoked", changes: { "invitation_id" => invitation.id })
      end
    end
    true
  end

  def leave!(membership)
    transition_membership!(membership, status: "left", reason: "left", event_type: "member_left")
  end

  def remove_member!(membership, reason:)
    raise InvalidAction if reason.to_s.strip.blank?

    transition_membership!(membership, status: "removed", reason: reason, event_type: "member_removed")
  end

  def suspend_administrator!(membership, reason:)
    require_seller!
    raise InvalidAction unless membership.role.in?(%w[primary deputy]) && reason.to_s.strip.present?
    event = nil
    ActsAsTenant.with_tenant(@shop) do
      Group.transaction do
        lock_actor_and_shop!
        group = Group.lock.find_by!(id: membership.group_id, shop_id: @shop.id)
        membership.lock!
        raise InvalidAction unless group.status.in?(%w[forming active])
        raise InvalidAction unless membership.status == "active" && membership.role.in?(%w[primary deputy])
        membership.update!(status: "suspended", suspended_at: Time.current, suspension_reason: reason.to_s.strip)
        revoke_membership_invitations!(membership)
        event = record_event!(group, "administrator_suspended", changes: {
          "user_id" => membership.user_id, "role" => membership.role, "reason" => reason.to_s.strip,
          "status" => [ "active", "suspended" ]
        })
        notify!(group, event, [ membership.user ], "administrator_suspended")
      end
    end
    enqueue_notifications
    true
  end

  def update_group!(group, attributes:)
    require_verified_actor!(:administer_group)
    ActsAsTenant.with_tenant(@shop) do
      Group.transaction do
        lock_actor_and_shop!
        group.lock!
        raise ActiveRecord::RecordNotFound unless group.shop_id == @shop.id
        if @actor.seller? && @actor.shop&.id == @shop.id
          require_seller!
        else
          authorize_group_admin!(group)
        end
        raise InvalidAction if group.status.in?(%w[suspended closed])
        changes = {}
        if attributes.key?(:name)
          changes["name"] = [ group.name, attributes[:name] ]
          group.name = attributes[:name]
        end
        if attributes.key?(:fulfillment_point_id)
          point = attributes[:fulfillment_point_id].present? ?
            FulfillmentPoint.where(active: true).find(attributes[:fulfillment_point_id]) : nil
          changes["fulfillment_point_id"] = [ group.fulfillment_point_id, point&.id ]
          changes["place_chosen_by_administrator"] = group.group_memberships.administrators.exists?(user_id: @actor.id)
          group.fulfillment_point = point
        end
        group.revision += 1
        group.save!
        event = record_event!(group, "group_updated", changes:)
        if changes["fulfillment_point_id"] && changes["fulfillment_point_id"].first != changes["fulfillment_point_id"].last
          GroupDeliveryWorkflow.invalidate_choices!(group, actor: @actor)
        end
        recipients = group.group_memberships.active.includes(:user).map(&:user) + [ @shop.user ]
        notify!(group, event, recipients, "group_updated")
      end
    end
    enqueue_notifications
    group
  end

  private
    def require_verified_actor!(action)
      raise Pundit::NotAuthorizedError unless @actor&.may_perform?(action) && Current.session&.user_id == @actor.id
    end

    def require_seller!
      raise Pundit::NotAuthorizedError unless @actor&.may_perform?(:administer_group) &&
        @actor.seller? && @actor.shop&.id == @shop.id && @shop.closed_at.nil? &&
        Current.session&.user_id == @actor.id
    end

    def lock_actor_and_shop!
      @actor.lock!("FOR NO KEY UPDATE")
      session = Session.lock.find_by(id: Current.session&.id, user_id: @actor.id)
      raise Pundit::NotAuthorizedError unless @actor.active? && session&.resume!

      @shop.lock!
    end

    def authorize_group_admin!(group)
      raise Pundit::NotAuthorizedError unless @actor.may_perform?(:administer_group)
      raise InvalidAction unless group.status.in?(%w[forming active])

      membership = group.group_memberships.find_by(user_id: @actor.id, status: "active", role: %w[primary deputy])
      raise Pundit::NotAuthorizedError unless membership
    end

    def authorize_inviter!(group, role)
      if @actor.seller? && @actor.shop&.id == @shop.id
        raise InvalidAction if group.status.in?(%w[suspended closed])
        raise Pundit::NotAuthorizedError if role == "member"
        if role == "deputy"
          raise InvalidAction if group.group_memberships.exists?(role: "primary", status: "active")
        end
        return
      end

      authorize_group_admin!(group)
      raise InvalidAction if group.status != "active"
      if role == "deputy"
        raise Pundit::NotAuthorizedError unless group.group_memberships.exists?(user_id: @actor.id, role: "primary", status: "active")
      elsif role == "primary"
        raise Pundit::NotAuthorizedError
      end
      raise InvalidAction if role == "deputy" && group.group_memberships.exists?(role: "deputy", status: "active")
    end

    def seller_invitation_for_role?(role)
      role.in?(%w[primary deputy]) && @actor.shop&.id == @shop.id
    end

    def create_consent!(group, email, attributes, role:)
      raise InvalidAction unless attributes.present?

      GroupConsent.create!(
        shop: @shop, group:, recorded_by: @actor,
        representative_name: attributes.fetch(:representative_name),
        representative_role: attributes.fetch(:representative_role),
        designated_email: email,
        designated_role: role,
        confirmed_at: Time.current,
        confirmation_channel: attributes.fetch(:confirmation_channel)
      )
    end

    def create_invitation!(group, email, role, consent)
      normalized_email = email.to_s.strip.downcase
      raise ActiveRecord::RecordInvalid, GroupInvitation.new(recipient_email: normalized_email) unless URI::MailTo::EMAIL_REGEXP.match?(normalized_email)
      existing = group.group_memberships.joins(:user).find_by(users: { email_address: normalized_email })
      raise InvalidAction if existing && !eligible_existing_membership?(existing, role)
      pending = group.group_invitations.pending.where(role:, recipient_email: normalized_email).where("expires_at > ?", Time.current).exists?
      raise InvalidAction if pending
      if role.in?(%w[primary deputy])
        group.group_invitations.pending.where(role:).update_all(revoked_at: Time.current)
      end

      token = SecureRandom.urlsafe_base64(32)
      invitation = GroupInvitation.create!(
        shop: @shop, group:, invited_by: @actor, group_consent: consent,
        recipient_email: normalized_email, role:, token_digest: self.class.token_digest(token),
        expires_at: INVITATION_TTL.from_now
      )
      [ invitation, token ]
    end

    def enforce_member_invitation_limits!(group, email)
      now = Time.current
      sent_count = ActsAsTenant.without_tenant do
        GroupInvitation.where(invited_by_id: @actor.id, role: "member")
          .where("created_at > ?", now - 24.hours).count
      end
      raise LimitExceeded if sent_count >= MEMBER_INVITATION_LIMIT
      recipient_count = group.group_invitations.where(recipient_email: email.to_s.strip.downcase)
        .where("created_at > ?", now - 24.hours).count
      raise LimitExceeded if recipient_count >= 1
    end

    def eligible_existing_membership?(membership, role)
      return true if membership.status.in?(%w[left removed])
      return false unless membership.status == "active"

      (role == "primary" && membership.role.in?(%w[member deputy])) ||
        (role == "deputy" && membership.role == "member")
    end

    def deliver_invitation!(invitation, token)
      GroupMailer.invitation(invitation, token).deliver_now
    end

    def revoke_after_delivery_failure(invitation)
      return unless invitation&.persisted?

      ActsAsTenant.with_tenant(@shop) do
        GroupInvitation.where(id: invitation.id, accepted_at: nil, revoked_at: nil).update_all(revoked_at: Time.current)
      end
    end

    def revoke_membership_invitations!(membership)
      GroupInvitation.pending.where(group_id: membership.group_id, invited_by_id: membership.user_id)
        .update_all(revoked_at: Time.current)
    end

    def transition_membership!(membership, status:, reason:, event_type:)
      group = membership.group
      event = nil
      ActsAsTenant.with_tenant(@shop) do
        Group.transaction do
          lock_actor_and_shop!
          group.lock!
          membership.lock!
          raise ActiveRecord::RecordNotFound unless membership.shop_id == @shop.id
          if status == "left"
            raise Pundit::NotAuthorizedError unless membership.user_id == @actor.id
            raise InvalidAction if membership.role == "primary"
            if membership.role == "deputy"
              raise InvalidAction unless group.group_memberships.exists?(role: "primary", status: "active")
            end
          else
            raise InvalidAction unless group.status.in?(%w[forming active])
            seller = @actor.seller? && @actor.shop&.id == @shop.id
            authorize_group_admin!(group) unless seller
            raise Pundit::NotAuthorizedError if membership.role.in?(%w[primary deputy])
          end
          raise InvalidAction unless membership.status == "active"

          membership.update!(status:, left_at: Time.current, departure_reason: reason.to_s.strip)
          revoke_membership_invitations!(membership)
          event = record_event!(group, event_type, actor: @actor, changes: {
            "membership_id" => membership.id, "status" => [ "active", status ], "reason" => reason.to_s.strip
          })
          recipients = if status == "left"
            group.group_memberships.active.where(role: %w[primary deputy]).includes(:user).map(&:user) + [ @shop.user ]
          else
            [ membership.user ]
          end
          notify!(group, event, recipients, event_type)
        end
      end
      enqueue_notifications
      true
    end

    def record_event!(group, event_type, actor: @actor, changes:)
      group.group_events.create!(shop: @shop, actor:, event_type:, event_data: changes, occurred_at: Time.current)
    end

    def notify!(group, event, recipients, kind)
      recipients.compact.uniq(&:id).each do |recipient|
        group.group_notifications.create!(shop: @shop, group_event: event, recipient:, kind:)
      end
    end

    def acceptance_recipients(group, role, previous_primary)
      if role == "primary" && previous_primary
        [ previous_primary.user, @actor, group.group_memberships.active.find_by(role: "deputy")&.user,
          @shop.user, *group.group_memberships.active.includes(:user).map(&:user) ]
      elsif role == "deputy"
        [ group.group_memberships.find_by(role: "primary")&.user, @actor, @shop.user ]
      else
        [ @actor ]
      end
    end

    def enqueue_notifications
      ActsAsTenant.with_tenant(@shop) do
        GroupNotification.pending_email.find_each do |notification|
          GroupNotificationDispatchJob.perform_later(notification.shop_id, notification.id)
        end
      end
    end

    def self.token_digest(token)
      Digest::SHA256.hexdigest(token.to_s)
    end
end
