class ShopSelection
  class InvalidSelection < StandardError; end
  class StaleContext < StandardError; end
  class Busy < StandardError; end
  class LockLost < StandardError; end

  def self.bootstrap!(user:, session:, track_activity: true)
    return unless user&.active? && session&.user_id == user.id
    return if session.shop_context_version.positive?

    shops = ShopAccess.available(user:).limit(2).to_a unless session.selected_shop_id
    return if shops && !shops.one?

    with_context_lock(session.id) do
      User.transaction do
        user.lock!("FOR NO KEY UPDATE")
        current_session = Session.lock.find_by(id: session.id, user_id: user.id)
        raise Pundit::NotAuthorizedError unless user.active? && current_session&.resume!(track_activity:)

        if current_session.shop_context_version.zero?
          shop_id = current_session.selected_shop_id || shops&.sole&.id
          shop = Shop.lock.find_by(id: shop_id)
          if shop_id
            selected_id = shop.id if ShopAccess.for(user:, shop:)
            current_session.update!(selected_shop_id: selected_id, shop_context_version: 1)
          end
        end
        Current.session = current_session
      end
    end
  end

  def self.select!(user:, session:, shop_id:, version:)
    raise InvalidSelection unless user && session&.user_id == user.id
    raise InvalidSelection unless shop_id.to_s.match?(/\A[1-9]\d{0,18}\z/) && shop_id.to_i <= 9_223_372_036_854_775_807

    with_context_lock(session.id) do
      User.transaction do
        user.lock!("FOR NO KEY UPDATE")
        current_session = Session.lock.find_by(id: session.id, user_id: user.id)
        raise Pundit::NotAuthorizedError unless user.active? && current_session&.resume!
        raise StaleContext unless version.to_s == current_session.shop_context_version.to_s

        shop = Shop.lock.find_by(id: shop_id)
        access = ShopAccess.for(user:, shop:)
        raise InvalidSelection unless access && (access.owner? || shop.closed_at.nil?)

        next_version = [ current_session.shop_context_version + 1, 2 ].max
        current_session.update!(selected_shop_id: shop.id, shop_context_version: next_version)
        Current.session = current_session
        access
      end
    end
  end

  def self.with_context_lock(session_id)
    raise InvalidSelection unless session_id.is_a?(Integer) && session_id.positive?

    high = session_id >> 32
    low = session_id & 0xffff_ffff
    low -= 0x1_0000_0000 if low >= 0x8000_0000
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      acquired = connection.uncached { connection.select_value("SELECT pg_try_advisory_lock(#{high}, #{low})") }
      raise Busy unless acquired

      begin
        yield
      ensure
        released = connection.uncached { connection.select_value("SELECT pg_advisory_unlock(#{high}, #{low})") }
        raise LockLost unless released
      end
    end
  end

  def self.verify_locked_context!(session)
    snapshot = Current.shop_context_snapshot
    return unless snapshot

    raise StaleContext unless session &&
      [ session.id, session.selected_shop_id, session.shop_context_version ] == snapshot
  end

  def self.lock_current_context!(user:)
    return unless Current.shop_context_snapshot
    raise ArgumentError, "Shop context requires an open transaction" unless User.connection.transaction_open?

    user.lock!("FOR NO KEY UPDATE")
    session = Session.lock.find_by(id: Current.session&.id, user_id: user.id)
    raise Pundit::NotAuthorizedError unless user.active? && session&.resume!
  end

  def self.clear_invalid!(user:, session:)
    raise InvalidSelection unless user && session&.user_id == user.id

    with_context_lock(session.id) do
      User.transaction do
        user.lock!("FOR NO KEY UPDATE")
        current_session = Session.lock.find_by(id: session.id, user_id: user.id)
        raise Pundit::NotAuthorizedError unless user.active? && current_session&.resume!

        if current_session.selected_shop_id
          shop = Shop.lock.find_by(id: current_session.selected_shop_id)
          unless ShopAccess.for(user:, shop:)
            current_session.update!(selected_shop_id: nil, shop_context_version: current_session.shop_context_version + 1)
          end
        end
        Current.session = current_session
      end
    end
  end
end
