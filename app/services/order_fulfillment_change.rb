class OrderFulfillmentChange
  class ModeChangeAfterDispatch < OrderWorkflow::InvalidTransition; end

  def initialize(order)
    @order = order
  end

  def propose!(target_slot_id:, final_at:, reason:)
    verify_order!
    raise OrderWorkflow::InvalidTransition if @order.order_fulfillment_proposals.exists?(status: "pending")

    slot, point = lock_target!(target_slot_id)
    terms = snapshot(slot, point)
    verify_target!(slot, point, final_at)
    @order.order_fulfillment_proposals.create!(
      shop: @order.shop, source_slot_id: @order.fulfillment_slot_id, target_slot: slot,
      source_revision: @order.fulfillment_revision, original_fulfillment: source_snapshot,
      proposed_fulfillment: terms, final_fulfillment_at: final_at, reason: reason
    )
  end

  def resolve!(proposal_id:, decision:)
    proposal = @order.order_fulfillment_proposals.lock.find_by(id: proposal_id, status: "pending")
    raise OrderWorkflow::InvalidTransition unless proposal && Order::TERMINAL_STATUSES.exclude?(@order.status)

    if decision == "accepted"
      verify_order!
      unless proposal.source_revision == @order.fulfillment_revision &&
          proposal.source_slot_id == @order.fulfillment_slot_id &&
          proposal.original_fulfillment == source_snapshot
        raise OrderWorkflow::InvalidTransition
      end
      slot, point = lock_target!(proposal.target_slot_id)
      raise OrderWorkflow::InvalidTransition unless snapshot(slot, point) == proposal.proposed_fulfillment

      verify_target!(slot, point, proposal.final_fulfillment_at)
      @order.send(:apply_fulfillment_revision!, slot, proposal.proposed_fulfillment, proposal.final_fulfillment_at)
    end
    proposal.send(:resolve!, decision)
    proposal
  end

  private
    def source_snapshot
      @order.effective_fulfillment.merge("confirmed_at" => @order.confirmed_fulfillment_at.iso8601(6))
    end

    def verify_order!
      unless %w[accepted preparing ready in_delivery].include?(@order.status) &&
          @order.confirmed_fulfillment.present? && !@order.order_cancellation_requests.exists?(status: "pending")
        raise OrderWorkflow::InvalidTransition
      end
    end

    def lock_target!(id)
      slots = FulfillmentSlot.where(id: [ @order.fulfillment_slot_id, id ]).order(:id).lock.index_by(&:id)
      slot = slots[id]
      raise OrderWorkflow::InvalidOperation unless slot

      point = FulfillmentPoint.lock.find(slot.fulfillment_point_id)
      [ slot, point ]
    end

    def verify_target!(slot, point, time)
      raise ModeChangeAfterDispatch if @order.fulfillment_mode_change_blocked?(point.mode)

      unless time >= slot.starts_at && time < slot.ends_at && time > Time.current
        raise OrderWorkflow::InvalidOperation
      end
      current_mode = @order.effective_fulfillment.dig("point", "mode")
      ready_for_delivery = @order.ready? && current_mode == "pickup" && point.mode == "delivery"
      if %w[ready in_delivery].include?(@order.status) && point.mode != current_mode && !ready_for_delivery
        raise OrderWorkflow::InvalidTransition
      end
      return if slot.id == @order.fulfillment_slot_id

      occupied = Order.occupying_slot.where(fulfillment_slot_id: slot.id).count + slot.anonymized_occupancy_count
      unless slot.active? && point.active? && slot.closes_at > Time.current && occupied < slot.capacity
        raise OrderWorkflow::InvalidTransition
      end
    end

    def snapshot(slot, point)
      {
        "point" => { "id" => point.id, "mode" => point.mode, "name" => point.name,
          "location" => point.location, "instructions" => point.instructions },
        "slot_id" => slot.id,
        "slot" => { "starts_at" => slot.starts_at.iso8601(6), "ends_at" => slot.ends_at.iso8601(6),
          "closes_at" => slot.closes_at.iso8601(6), "capacity" => slot.capacity }
      }
    end
end
