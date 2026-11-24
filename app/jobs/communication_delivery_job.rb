class CommunicationDeliveryJob < ApplicationJob
  queue_as :default
  retry_on StandardError, wait: 1.minute, attempts: 5

  def perform(recipient_id)
    reference = CommunicationRecipient.includes(:communication).find_by(id: recipient_id)
    return unless reference

    if reference.channel == "app"
      deliver_app(reference)
    else
      deliver_email(reference)
    end
  end

  private
    def deliver_app(reference)
      ActsAsTenant.without_tenant do
        CommunicationRecipient.transaction do
          user, author, communication, recipient = lock_context(reference)
          return unless recipient&.pending?
          return if paused_or_unauthorized?(author, communication)
          unless eligible?(user, communication, recipient)
            suppress!(recipient, suppression_reason(user, communication, recipient))
            return
          end

          recipient.update!(status: "sent", delivered_at: Time.current, last_error_code: nil)
          PersonalNotification.record!(user:, kind: "communication",
            source_key: "communication_recipient:#{recipient.id}")
        end
      end
    rescue ActiveRecord::RecordNotFound
      nil
    end

    def deliver_email(reference)
      attempt = NotificationEmailAttempt.claim(reference)
      return unless attempt

      ActsAsTenant.without_tenant do
        CommunicationRecipient.transaction do
          user, author, communication, recipient = lock_context(reference)
          return unless NotificationEmailAttempt.current?(recipient, attempt)
          if paused_or_unauthorized?(author, communication)
            recipient.update!(status: "pending", attempts: recipient.attempts - 1, last_error_code: nil)
            return
          end
          unless eligible?(user, communication, recipient) && user.alert_email_addresses.any?
            suppress!(recipient, suppression_reason(user, communication, recipient))
            return
          end

          NotificationEmailAttempt.deliver(recipient, sent: { delivered_at: Time.current }) do
            CommunicationMailer.notice(recipient.id).deliver_now
          end
        end
      end
    end

    def lock_context(reference)
      communication_reference = reference.communication
      users = User.where(id: [ reference.user_id, communication_reference.author_id ].uniq)
        .order(:id).lock("FOR NO KEY UPDATE").to_a
      user = users.find { |candidate| candidate.id == reference.user_id }
      author = users.find { |candidate| candidate.id == communication_reference.author_id }

      shop = Shop.lock.find_by(id: communication_reference.shop_id) if communication_reference.shop_id
      group_ids = CommunicationRecipientGroup.where(communication_recipient_id: reference.id).order(:group_id).pluck(:group_id)
      if shop && group_ids.any?
        ActsAsTenant.with_tenant(shop) { Group.where(id: group_ids).order(:id).lock.load }
      end
      if shop && communication_reference.weekly_offer_id
        ActsAsTenant.with_tenant(shop) do
          WeeklyOffer.lock.find_by(id: communication_reference.weekly_offer_id, shop_id: shop.id)
        end
      end

      communication = Communication.lock.find_by(id: communication_reference.id)
      recipient = CommunicationRecipient.lock.find_by(id: reference.id)
      [ user, author, communication, recipient ]
    end

    def eligible?(user, communication, recipient)
      return false unless user&.active? && communication&.confirmed? &&
        communication.author&.active? &&
        (communication.shop.nil? || communication.shop.closed_at.nil?) &&
        (communication.weekly_offer.nil? || communication.weekly_offer.published?) &&
        recipient.confirmed_revision == communication.confirmed_revision &&
        !preference_withdrawn?(user, communication, recipient) &&
        NotificationPreferences.enabled?(user:, category: communication.category, channel: recipient.channel)

      context_valid, = CommunicationWorkflow.delivery_context(recipient)
      context_valid
    end

    def paused_or_unauthorized?(author, communication)
      return false unless communication&.scope_kind == "shop" && communication.shop

      shop = communication.shop
      ActsAsTenant.with_tenant(shop) do
        return true if CommunicationDeliveryPause.open.exists?(communication:)

        access = ShopAccess.for(user: author, shop:)
        return false if author&.active? && author.email_verified? && shop.closed_at.nil? &&
          access&.allows?(:communications) && (!access.owner? || author.seller?)

        reason = if author&.account_closed_at?
          "account_closed"
        elsif author&.moderation_suspended?
          "account_suspended"
        else
          "access_unavailable"
        end
        CommunicationDeliveryControl.pause!(communication:, reason:)
        true
      end
    end

    def suppression_reason(user, communication, recipient)
      return "account_inactive" unless user&.active?
      return "communication_unavailable" unless communication&.confirmed?
      return "account_suspended" unless communication.author&.active?
      return "communication_unavailable" if communication.shop&.closed_at.present? ||
        (communication.weekly_offer && !communication.weekly_offer.published?)
      return "preference_disabled" unless NotificationPreferences.enabled?(
        user:, category: communication.category, channel: recipient.channel
      )
      return "preference_withdrawn" if preference_withdrawn?(user, communication, recipient)
      if communication.target_kind == "groups"
        contexts = recipient.communication_recipient_groups.includes(:group).to_a
        return "group_suspended" if contexts.any? { |context| context.group.status == "suspended" }
        return "membership_revoked" if contexts.none? do |context|
          membership = context.group.group_memberships.find_by(user_id: user.id, status: "active")
          context.group.active? && membership&.joined_at == context.membership_joined_at
        end
      end

      "target_access_revoked"
    end

    def preference_withdrawn?(user, communication, recipient)
      preference = NotificationPreference.find_by(user:, category: communication.category, channel: recipient.channel)
      return false unless preference

      NotificationPreferenceEvent.where(user:, notification_preference: preference, enabled: false)
        .where("revision > ?", recipient.confirmed_preference_revision).exists?
    end

    def suppress!(recipient, reason)
      recipient.update!(status: "suppressed", suppression_reason: reason, last_error_code: nil)
    end
end
