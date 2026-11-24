class CommunicationPolicy < ApplicationPolicy
  def index?
    user&.active?
  end

  def show?
    return false unless user&.active?
    return true if record.author_id == user.id && author_access?
    return false unless record.confirmed?
    if record.target_kind == "groups" && record.category == "group_announcements"
      return self.class::Scope.new(user, Communication.where(id: record.id)).resolve.exists?
    end

    recipient = record.communication_recipients.where(user_id: user.id, status: %w[sent unknown]).first
    return false unless recipient

    case record.target_kind
    when "groups"
      ActsAsTenant.with_tenant(record.shop) do
        recipient.communication_recipient_groups.includes(:group).any? do |context|
          membership = context.group.group_memberships.find_by(user_id: user.id, status: "active")
          context.group.active? && membership&.joined_at == context.membership_joined_at
        end
      end
    when "shop_followers"
      ActsAsTenant.with_tenant(record.shop) { ShopFollow.exists?(shop_id: record.shop_id, user_id: user.id) }
    when *Communication::PLATFORM_TARGET_KINDS
      true
    else
      false
    end
  end

  def create?
    return false unless user&.active? && user.email_verified?
    if record.scope_kind == "shop"
      access = ShopAccess.resolve(user:)
      return false unless access && access.shop.closed_at.nil?
      return false if record.shop_id && record.shop_id != access.shop.id

      return (access.owner? && user.seller?) || (access.staff? && access.allows?("communications"))
    end
    return false unless record.scope_kind == "platform"

    platform_access?
  end

  def update?
    create? && record.author_id == user.id && record.draft?
  end

  def preview?
    update?
  end

  def confirm?
    create? && record.author_id == user.id && (record.draft? || record.confirmed?)
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      ActsAsTenant.without_tenant do
        owned = scope.where(author_id: user.id).where(scope_kind: "platform")
          .or(scope.where(author_id: user.id, scope_kind: "shop", shop_id: owner_shop_id))
        access = ShopAccess.resolve(user:)
        if access&.staff? && access.allows?("communications")
          owned = owned.or(scope.where(author_id: user.id, scope_kind: "shop", shop_id: access.shop.id))
        end
        recipients = CommunicationRecipient.where(user_id: user.id, status: %w[sent unknown])
        group_recipients = CommunicationRecipientGroup.joins(:group)
          .joins("INNER JOIN group_memberships ON group_memberships.group_id = communication_recipient_groups.group_id " \
            "AND group_memberships.shop_id = communication_recipient_groups.shop_id")
          .where(communication_recipient_id: recipients.select(:id))
          .where(group_memberships: { user_id: user.id, status: "active" })
          .where(groups: { status: "active" })
          .where("group_memberships.joined_at = communication_recipient_groups.membership_joined_at")
          .select(:communication_recipient_id)
        group_communications = scope.where(status: "confirmed", target_kind: "groups")
          .where(id: recipients.where(id: group_recipients).select(:communication_id))
        canonical_messages = MessagePolicy::Scope.new(user, Message.all).resolve.where(status: "published")
          .joins(:conversation)
          .where(conversations: { scope_kind: "group" })
          .where("conversations.shop_id = communications.shop_id AND messages.author_id = communications.author_id")
          .where("messages.idempotency_key = CONCAT('communication:', communications.id, ':revision:', communications.confirmed_revision)")
          .where("conversations.group_id IN (SELECT group_id FROM communication_targets WHERE communication_id = communications.id)")
        group_communications = group_communications.where.not(category: "group_announcements")
          .or(group_communications.where(canonical_messages.arel.exists))
        followed_communications = scope.where(status: "confirmed", target_kind: "shop_followers")
          .where(shop_id: ShopFollow.where(user_id: user.id).select(:shop_id))
          .where(id: recipients.select(:communication_id))
        platform_communications = scope.where(status: "confirmed", target_kind: Communication::PLATFORM_TARGET_KINDS)
          .where(id: recipients.select(:communication_id))

        owned.or(group_communications).or(followed_communications).or(platform_communications).distinct
      end
    end
  end

  private
    def author_access?
      return true unless record.scope_kind == "shop"
      return true if selected_owner?(record.shop)

      access = ShopAccess.resolve(user:)
      access&.staff? && access.shop.id == record.shop_id && access.allows?("communications")
    end

    def platform_access?
      session = Current.session
      user.platform_admin? && session&.mfa_verified_at.present? &&
        session.created_at > Time.current - Session::ADMIN_MAX_AGE &&
        (session.last_activity_at || session.created_at) > Time.current - Session::ADMIN_IDLE_TIMEOUT
    end
end
