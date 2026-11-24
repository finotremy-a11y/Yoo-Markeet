class WeeklyOfferWorkflow
  class InvalidAction < StandardError; end
  class StalePreview < InvalidAction; end

  def self.prepare!(actor:, shop:, attributes:, product_ids:, group_ids:, offer: nil, expected_revision: nil)
    new(actor, shop).prepare!(attributes:, product_ids:, group_ids:, offer:, expected_revision:)
  end

  def self.preview!(actor:, offer:)
    new(actor, offer.shop).preview!(offer)
  end

  def self.publish!(actor:, offer:, token:)
    new(actor, offer.shop).publish!(offer, token:)
  end

  def self.close!(actor:, offer:)
    new(actor, offer.shop).close!(offer)
  end

  def initialize(actor, shop)
    @actor, @shop = actor, shop
  end

  def prepare!(attributes:, product_ids:, group_ids:, offer:, expected_revision:)
    products = normalize_ids(product_ids)
    groups = normalize_ids(group_ids)
    result = nil
    in_transaction do
      lock_groups!(groups)
      if offer
        offer = WeeklyOffer.lock.find(offer.id)
        raise InvalidAction unless offer.draft? && expected_revision.to_s == offer.revision.to_s
      else
        offer = WeeklyOffer.new(shop: @shop, created_by: @actor)
      end
      selected_products = Product.where(id: products).order(:id).lock.to_a
      raise InvalidAction unless selected_products.size == products.size

      offer.assign_attributes(attributes.to_h.stringify_keys.slice("title", "body", "week_starts_on", "orders_close_at"))
      offer.revision += 1
      offer.save!
      offer.weekly_offer_items.destroy_all
      offer.weekly_offer_targets.destroy_all
      products.each { |id| offer.weekly_offer_items.create!(shop: @shop, product_id: id) }
      groups.each { |id| offer.weekly_offer_targets.create!(shop: @shop, group_id: id) }
      event!(offer, "prepared", SecureRandom.uuid, snapshot(offer))
      result = offer
    end
    result
  end

  def preview!(offer)
    result = nil
    in_transaction do
      groups = lock_groups!(offer.weekly_offer_targets.order(:group_id).pluck(:group_id))
      offer = WeeklyOffer.lock.find(offer.id)
      raise InvalidAction unless offer.draft?
      data = publishable_snapshot!(offer, groups)
      token = verifier.generate({ "session_id" => @session.id, "actor_id" => @actor.id, "snapshot" => data }, expires_in: 30.minutes, purpose: "weekly-offer-publication")
      result = { token: token, snapshot: data }
    end
    result
  end

  def publish!(offer, token:)
    result = nil
    in_transaction do
      groups = lock_groups!(offer.weekly_offer_targets.order(:group_id).pluck(:group_id))
      offer = WeeklyOffer.lock.find(offer.id)
      data = verifier.verified(token.to_s, purpose: "weekly-offer-publication")
      raise StalePreview unless data.is_a?(Hash) && data["session_id"] == @session.id && data["actor_id"] == @actor.id
      key = "publish:#{Digest::SHA256.hexdigest(token.to_s)}"
      if offer.weekly_offer_events.exists?(action: "published", idempotency_key: key)
        result = offer
        next
      end
      raise StalePreview unless offer.draft? && data["snapshot"] == publishable_snapshot!(offer, groups)

      offer.published_at = Time.current
      offer.publish!
      event!(offer, "published", key, data.fetch("snapshot"))
      result = offer
    end
    result
  end

  def close!(offer)
    result = nil
    in_transaction do
      lock_groups!(offer.weekly_offer_targets.order(:group_id).pluck(:group_id))
      offer = WeeklyOffer.lock.find(offer.id)
      if offer.closed?
        result = offer
        next
      end
      raise InvalidAction unless offer.published?

      offer.close!
      event!(offer, "closed", "close", { "revision" => offer.revision })
      result = offer
    end
    result
  end

  private
    def in_transaction
      raise Pundit::NotAuthorizedError unless @actor&.id && @shop&.id && Current.session&.user_id == @actor.id

      ActsAsTenant.with_tenant(@shop) do
        WeeklyOffer.transaction do
          @actor.lock!("FOR NO KEY UPDATE")
          @session = Session.lock.find_by(id: Current.session.id, user_id: @actor.id)
          raise Pundit::NotAuthorizedError unless @session&.resume!
          @shop.lock!
          access = ShopAccess.resolve(user: @actor)
          allowed = (@actor.seller? && @shop.user_id == @actor.id) ||
            (access&.staff? && access.shop.id == @shop.id && access.allows?("group_offers"))
          raise Pundit::NotAuthorizedError unless @actor.may_perform?(:administer_group) && allowed && @shop.closed_at.nil?
          yield
        end
      end
    end

    def normalize_ids(values)
      ids = Array(values).reject(&:blank?).map do |value|
        raise InvalidAction unless value.to_s.match?(/\A[1-9]\d*\z/)
        id = value.to_i
        raise InvalidAction if id > 9_223_372_036_854_775_807
        id
      end
      ids.uniq.sort
    end

    def lock_groups!(ids)
      groups = Group.where(id: ids).order(:id).lock.to_a
      raise InvalidAction unless groups.size == ids.size
      groups
    end

    def publishable_snapshot!(offer, groups)
      raise StalePreview unless groups.any? && groups.all?(&:active?) && offer.orders_close_at > Time.current
      product_ids = offer.weekly_offer_items.order(:product_id).pluck(:product_id)
      products = Product.where(id: product_ids).order(:id).lock.to_a
      raise StalePreview if products.empty? || products.size != product_ids.size ||
        products.any? { |p| !p.published? || !p.available? || p.moderation_status == "suspended" }
      snapshot(offer, groups: groups, products: products)
    end

    def snapshot(offer, groups: nil, products: nil)
      groups ||= offer.weekly_offer_targets.includes(:group).order(:group_id).map(&:group)
      products ||= offer.weekly_offer_items.includes(:product).order(:product_id).map(&:product)
      { "offer_id" => offer.id, "shop_id" => @shop.id, "revision" => offer.revision,
        "title" => offer.title, "body" => offer.body, "week_starts_on" => offer.week_starts_on.iso8601,
        "orders_close_at" => offer.orders_close_at.iso8601(6),
        "groups" => groups.map { |g| { "id" => g.id, "name" => g.name, "revision" => g.revision, "status" => g.status } },
        "products" => products.map { |p| { "id" => p.id, "name" => p.name, "updated_at" => p.updated_at.iso8601(6) } } }
    end

    def verifier
      Rails.application.message_verifier("weekly-offer-preview")
    end

    def event!(offer, action, key, data)
      offer.weekly_offer_events.create!(shop: @shop, actor: @actor, session_id: @session.id,
        action: action, occurred_at: Time.current, idempotency_key: key, event_data: data)
    end
end
