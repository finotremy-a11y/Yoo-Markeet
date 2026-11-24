class CommunicationDeliveryControl
  class InvalidAction < StandardError; end

  # The caller holds the shop lock; delivery and rights changes use the same lock.
  def self.pause_for!(shop:, author:, reason:, actor: nil)
    raise ArgumentError, "Invalid pause reason" unless CommunicationDeliveryPause::REASONS.include?(reason)

    ActsAsTenant.with_tenant(shop) do
      outstanding = CommunicationRecipient.where(status: %w[pending sending unknown]).select(:communication_id)
      Communication.where(shop_id: shop.id, author_id: author.id, status: "confirmed", id: outstanding)
        .order(:id).lock.each do |communication|
        pause!(communication:, reason:, actor:)
      end
    end
  end

  # The caller holds the shop and communication locks.
  def self.pause!(communication:, reason:, actor: nil)
    ActsAsTenant.with_tenant(communication.shop) do
      CommunicationDeliveryPause.open.find_or_create_by!(shop: communication.shop, communication:) do |pause|
        pause.reason = reason
        pause.paused_at = Time.current
        pause.paused_by = actor
      end
    end
  end

  def self.resume!(actor:, pause:)
    reference = Communication.find_by!(id: pause.communication_id, shop_id: pause.shop_id)
    raise Pundit::NotAuthorizedError unless actor&.id && Current.session&.user_id == actor.id

    pending_ids = []
    CommunicationDeliveryPause.transaction do
      users = User.where(id: [ actor.id, reference.author_id ].uniq).order(:id).lock("FOR NO KEY UPDATE").to_a
      owner = users.find { |user| user.id == actor.id }
      author = users.find { |user| user.id == reference.author_id }
      session = Session.lock.find_by(id: Current.session.id, user_id: actor.id)
      shop = Shop.lock.find(pause.shop_id)
      communication = Communication.lock.find_by!(id: reference.id, shop_id: shop.id)
      ActsAsTenant.with_tenant(shop) do
        pause = CommunicationDeliveryPause.lock.find_by!(id: pause.id, communication_id: communication.id)
        access = ShopAccess.for(user: author, shop:)
        raise Pundit::NotAuthorizedError unless owner&.active? && owner.email_verified? && owner.seller? &&
          shop.user_id == owner.id && shop.closed_at.nil? && session&.resume! &&
          author&.active? && author.email_verified? && access&.allows?(:communications)
        raise InvalidAction unless pause.resumed_at.nil? && communication.confirmed?

        pause.update!(resumed_by: owner, resumed_at: Time.current)
        pending_ids = communication.communication_recipients.where(status: "pending").pluck(:id)
      end
    end
    pending_ids.each { |id| CommunicationDeliveryJob.perform_later(id) }
    pause
  end
end
