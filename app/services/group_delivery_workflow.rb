class GroupDeliveryWorkflow
  class InvalidAction < OrderWorkflow::InvalidTransition; end
  class Changed < InvalidAction; end

  def self.create!(actor:, group:, weekly_offer_id:, slot_id:, final_at:)
    new(actor).create!(group, weekly_offer_id, slot_id, final_at)
  end

  def self.propose!(actor:, delivery:, target_slot_id:, final_at:, reason:, idempotency_key:)
    new(actor).propose!(delivery, target_slot_id, final_at, reason, idempotency_key)
  end

  def self.respond!(actor:, proposal:, order_id:, decision:)
    new(actor).respond!(proposal, order_id, decision)
  end

  def self.withdraw!(actor:, proposal:)
    new(actor).withdraw!(proposal)
  end

  def self.cohort_changed!(delivery, actor:)
    delivery.lock!
    delivery.send(:advance_cohort!)
    new(actor).invalidate!(delivery)
  end

  def self.invalidate_choices!(group, actor:)
    GroupDelivery.where(group_id: group.id).order(:id).lock.each do |delivery|
      new(actor).invalidate!(delivery)
    end
  end

  def initialize(actor)
    @actor = actor
  end

  def create!(group, offer_id, slot_id, time)
    transact do
      require_seller!
      group = Group.lock.find(group.id)
      offer = WeeklyOffer.lock.find(offer_id)
      unless group.status == "active" && offer.status == "published" &&
          offer.orders_close_at > Time.current &&
          WeeklyOfferTarget.exists?(weekly_offer_id: offer.id, group_id: group.id)
        raise InvalidAction
      end
      slot = FulfillmentSlot.lock.find(slot_id)
      point = FulfillmentPoint.lock.find(slot.fulfillment_point_id)
      choice_for!(group, point.id)
      final_at = parse_time(time)
      verify_slot!(slot, point, final_at, new_admission: true)
      delivery = GroupDelivery.create!(shop: @shop, group:, weekly_offer: offer)
      version = delivery.group_delivery_versions.create!(shop: @shop, number: 1,
        fulfillment_slot: slot, final_fulfillment_at: final_at, fulfillment: snapshot(slot, point), confirmed_by: @actor)
      delivery.send(:apply_version!, version)
      group.group_events.create!(shop: @shop, actor: @actor, event_type: "delivery_confirmed",
        occurred_at: Time.current, event_data: { "group_delivery_id" => delivery.id, "version" => 1 })
      delivery
    end
  end

  def propose!(reference, slot_id, time, reason, key)
    raise InvalidAction unless key.is_a?(String) && key.present? && key.length <= 128 &&
      reason.is_a?(String) && reason.strip.present? && reason.length <= 2000

    transact do
      require_seller!
      delivery = lock_delivery(reference.id)
      orders = cohort(delivery)
      slot, point = target_for!(delivery, slot_id)
      final_at = parse_time(time)
      terms = snapshot(slot, point)
      existing = delivery.group_delivery_proposals.find_by(idempotency_key: key)
      if existing
        unless existing.proposed_by_id == @actor.id && existing.target_slot_id == slot.id &&
            existing.proposed_fulfillment == terms && existing.final_fulfillment_at == final_at &&
            existing.reason == reason.strip
          raise InvalidAction
        end
        next existing
      end
      unless delivery.status == "confirmed" && orders.any? &&
          !delivery.group_delivery_proposals.exists?(status: "pending")
        raise InvalidAction
      end
      choice = choice_for!(delivery.group, point.id)
      verify_orders!(orders, point.mode)
      verify_slot!(slot, point, final_at, new_admission: slot.id != delivery.current_version.fulfillment_slot_id)
      proposal = delivery.group_delivery_proposals.create!(shop: @shop, source_version: delivery.current_version,
        source_cohort_revision: delivery.cohort_revision, target_slot: slot, proposed_by: @actor,
        place_choice_event: choice, proposed_fulfillment: terms, final_fulfillment_at: final_at,
        reason: reason.strip, idempotency_key: key)
      orders.each do |order|
        proposal.group_delivery_responses.create!(shop: @shop, group_delivery: delivery, order:, buyer_id: order.user_id,
          source_fulfillment_revision: order.fulfillment_revision)
        record!(order, "propose_group_delivery", proposal)
      end
      proposal
    end
  end

  def respond!(reference, order_id, decision)
    raise InvalidAction unless %w[accepted denied].include?(decision)

    result = transact do
      delivery = lock_delivery(reference.group_delivery_id)
      orders = cohort(delivery)
      proposal = delivery.group_delivery_proposals.lock.find(reference.id)
      response = proposal.group_delivery_responses.lock.find_by(order_id: order_id)
      order = Order.lock.find_by(id: order_id, user_id: @actor.id)
      raise Pundit::NotAuthorizedError unless order && response&.buyer_id == @actor.id

      if response.decision == decision && %w[pending applied denied].include?(proposal.status)
        next proposal
      end
      raise Changed if proposal.status == "voided"
      raise InvalidAction unless proposal.status == "pending" && response.decision == "pending"

      unless current_proposal?(delivery, proposal, orders)
        void!(proposal)
        next :changed
      end
      if decision == "denied"
        response.send(:answer!, decision)
        record!(order, "deny_group_delivery", proposal)
        proposal.send(:resolve!, "denied")
        notify_resolution!(proposal, "withdraw_group_delivery", except_order_id: order.id)
        next proposal
      end
      slot, point = target_for!(delivery, proposal.target_slot_id)
      unless snapshot(slot, point) == proposal.proposed_fulfillment
        void!(proposal)
        next :changed
      end

      verify_orders!(orders, point.mode)
      verify_slot!(slot, point, proposal.final_fulfillment_at,
        new_admission: slot.id != delivery.current_version.fulfillment_slot_id)
      response.send(:answer!, decision)
      record!(order, "accept_group_delivery", proposal)
      apply!(delivery, proposal, orders, slot) unless proposal.group_delivery_responses.exists?(decision: "pending")
      proposal
    end
    raise Changed if result == :changed

    result
  end

  def withdraw!(reference)
    transact do
      require_seller!
      delivery = lock_delivery(reference.group_delivery_id)
      cohort(delivery)
      proposal = delivery.group_delivery_proposals.lock.find(reference.id)
      next proposal if proposal.status == "withdrawn"
      raise InvalidAction unless proposal.status == "pending"

      proposal.send(:resolve!, "withdrawn")
      notify_resolution!(proposal, "withdraw_group_delivery")
      proposal
    end
  end

  def invalidate!(delivery)
    @shop = delivery.shop
    delivery.group_delivery_proposals.where(status: "pending").order(:id).lock.each { |proposal| void!(proposal) }
  end

  private
    def transact
      GroupDelivery.transaction(requires_new: true) do
        @actor, @session = OrderActorLock.call(actor: @actor)
        @shop = Shop.lock.find(ActsAsTenant.current_tenant.id)
        raise InvalidAction if @shop.closed_at?

        yield
      end
    end

    def require_seller!
      owner = @actor.seller? && @shop.user_id == @actor.id
      collaborator = ShopAccess.staff_allows?(user: @actor, shop: @shop, permission: "deliveries")
      raise Pundit::NotAuthorizedError unless owner || collaborator
    end

    def seller_actor?
      @shop.user_id == @actor.id ||
        ShopAccess.staff_allows?(user: @actor, shop: @shop, permission: "deliveries")
    end

    def lock_delivery(id)
      candidate = GroupDelivery.find(id)
      Group.lock.find(candidate.group_id)
      WeeklyOffer.lock.find(candidate.weekly_offer_id)
      GroupDelivery.lock.find(id)
    end

    def cohort(delivery)
      Order.where(group_delivery_id: delivery.id).ongoing.order(:id).lock.to_a
    end

    def parse_time(value)
      return value.utc if value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)
      raise InvalidAction unless value.is_a?(String) && value.match?(/(?:Z|[+-]\d{2}:\d{2})\z/)

      Time.iso8601(value).utc
    rescue ArgumentError
      raise InvalidAction
    end

    def choice_for!(group, point_id)
      raise InvalidAction unless group.fulfillment_point_id == point_id

      choice = group.group_events.where(event_type: "group_updated")
        .where("event_data ? 'fulfillment_point_id'").order(:id).last
      valid = choice && choice.event_data.fetch("fulfillment_point_id").last == point_id
      admin_choice = choice&.event_data&.fetch("place_chosen_by_administrator", nil)
      if admin_choice.nil? && choice
        admin_choice = group.group_memberships.where(user_id: choice.actor_id, role: %w[primary deputy])
          .where(joined_at: ..choice.occurred_at).exists?
      end
      raise InvalidAction unless valid && admin_choice

      choice
    end

    def target_for!(delivery, id)
      slots = FulfillmentSlot.where(id: [ delivery.current_version.fulfillment_slot_id, id ]).order(:id).lock.index_by(&:id)
      slot = slots[id.to_i]
      raise InvalidAction unless slot

      [ slot, FulfillmentPoint.lock.find(slot.fulfillment_point_id) ]
    end

    def snapshot(slot, point)
      FulfillmentSnapshot.call(slot:, point:)
    end

    def verify_slot!(slot, point, time, new_admission:)
      raise InvalidAction unless time > Time.current && time >= slot.starts_at && time < slot.ends_at
      if new_admission && (!slot.active? || !point.active? || slot.closes_at <= Time.current)
        raise InvalidAction
      end
    end

    def verify_orders!(orders, mode)
      orders.each do |order|
        raise InvalidAction if order.order_cancellation_requests.exists?(status: "pending")
        raise InvalidAction if order.fulfillment_mode_change_blocked?(mode)
        if order.ready? && order.effective_fulfillment.dig("point", "mode") == "delivery" && mode == "pickup"
          raise InvalidAction
        end
      end
    end

    def current_proposal?(delivery, proposal, orders)
      return false unless delivery.current_version_id == proposal.source_version_id &&
        delivery.cohort_revision == proposal.source_cohort_revision

      expected = proposal.group_delivery_responses.order(:order_id).pluck(:order_id, :source_fulfillment_revision)
      return false unless expected == orders.map { |order| [ order.id, order.fulfillment_revision ] }

      choice_for!(delivery.group, proposal.proposed_fulfillment.dig("point", "id"))
      true
    rescue InvalidAction
      false
    end

    def apply!(delivery, proposal, orders, slot)
      moving = orders.count { |order| order.fulfillment_slot_id != slot.id }
      occupied = Order.occupying_slot.where(fulfillment_slot_id: slot.id).count + slot.anonymized_occupancy_count
      raise InvalidAction if moving.positive? && occupied + moving > slot.capacity

      version = delivery.group_delivery_versions.create!(shop: @shop, number: delivery.current_version.number + 1,
        fulfillment_slot: slot, final_fulfillment_at: proposal.final_fulfillment_at,
        fulfillment: proposal.proposed_fulfillment, confirmed_by_id: proposal.proposed_by_id,
        group_delivery_proposal: proposal)
      orders.each do |order|
        from_status = order.status
        order.send(:apply_group_delivery_version!, version)
        record!(order, "group_delivery_changed", proposal, from_status:)
      end
      delivery.send(:apply_version!, version)
      proposal.send(:resolve!, "applied")
      delivery.group.group_events.create!(shop: @shop, event_type: "delivery_changed", occurred_at: Time.current,
        event_data: { "group_delivery_id" => delivery.id, "version" => version.number })
    end

    def record!(order, action, proposal, from_status: order.status)
      event = order.order_events.create!(shop: @shop, actor: @actor, session_id: Current.session.id,
        actor_role: seller_actor? ? "seller" : "buyer", action:, from_status:, to_status: order.status,
        operation: { "group_delivery_proposal_id" => proposal.id,
          "group_delivery_terms" => proposal.proposed_fulfillment,
          "final_fulfillment_at" => proposal.final_fulfillment_at.iso8601(6) })
      notification = OrderNotificationRecorder.call(event:)
      OrderEvent.where(id: event.id).update_all(notification_recorded_at: Time.current)
      ActiveRecord.after_all_transactions_commit do
        OrderNotificationEmailJob.perform_later(@shop.id, notification.id)
      end
      event
    end

    def notify_resolution!(proposal, action, except_order_id: nil)
      ids = proposal.group_delivery_responses.where.not(order_id: nil).pluck(:order_id)
      Order.where(id: ids).where.not(id: except_order_id).order(:id).lock.each do |order|
        record!(order, action, proposal) if order.user_id
      end
    end

    def void!(proposal)
      proposal.send(:resolve!, "voided")
      notify_resolution!(proposal, "group_delivery_obsolete")
    end
end
