require "minitest/autorun"
require_relative "../../lib/billing_b2b_delivery_proof_history"

class BillingB2bDeliveryProofHistoryTest < Minitest::Test
  Proof = Struct.new(:id, :shop_id, :order_id, :delivery_note_id, keyword_init: true)
  Event = Struct.new(:id, :shop_id, :order_id, :delivery_note_id, :proof_id, :actor_id,
    :action, :event_method, :review_event_id, :reason, keyword_init: true)

  def setup
    @proof = Proof.new(id: 1, shop_id: 2, order_id: 3, delivery_note_id: 4)
    @view = event(id: 5, action: "view", event_method: "private_view_test")
    @verify = event(id: 6, action: "verify", event_method: "human_visual_test", review_event_id: 5)
  end

  def test_a_matching_visual_attestation_requires_a_prior_view_by_the_same_actor
    assert BillingB2bDeliveryProofHistory.validate!(proof: @proof, history: [ @view, @verify ])
    assert_invalid :review_missing, []
    assert_invalid :review_missing, [ @view ]
    assert_invalid :invalid_review, [ @view, @verify.dup.tap { |event| event.actor_id = 9 } ]
    assert_invalid :invalid_review, [ @view, @verify.dup.tap { |event| event.review_event_id = 99 } ]
    assert_invalid :invalid_review, [ @view, @verify.dup.tap { |event| event.id = 4 } ]
  end

  def test_return_contestation_unknown_events_and_foreign_identity_fail_closed
    returned = event(id: 7, action: "contest", event_method: "human_report_test", reason: "return")
    assert_invalid :contested, [ @view, @verify, returned ]
    assert_invalid :unknown_event, [ @view, @verify, event(id: 8, action: "unknown", event_method: "unknown") ]
    assert_invalid :unknown_event, [ @view, @verify.dup.tap { |event| event.shop_id = 99 } ]
    assert_invalid :unknown_event, [ @view, @verify, returned.dup.tap { |event| event.reason = "invented" } ]
  end

  private
    def event(**attributes)
      Event.new({ shop_id: 2, order_id: 3, delivery_note_id: 4, proof_id: 1, actor_id: 7 }.merge(attributes))
    end

    def assert_invalid(code, history)
      error = assert_raises(BillingB2bDeliveryProofHistory::Invalid) do
        BillingB2bDeliveryProofHistory.validate!(proof: @proof, history:)
      end
      assert_equal code, error.code
    end
end
