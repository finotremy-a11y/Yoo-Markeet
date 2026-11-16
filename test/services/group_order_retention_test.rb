require "test_helper"
require_relative "../support/group_order_test_setup"

class GroupOrderRetentionTest < ActiveSupport::TestCase
  include GroupOrderTestSetup

  setup { build_group_order_scenario }
  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "five year termination boundary removes personal copies but keeps the shared version for another order" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    proposal = propose_group_change
    answer_group_change(proposal, first, @buyer)
    answer_group_change(proposal, second, @member)
    response = proposal.group_delivery_responses.find_by!(order: first)
    second_response = proposal.group_delivery_responses.find_by!(order: second)
    version_id = first.reload.group_delivery_version_id
    second_summary = second.reload.summary.deep_dup
    event = seller_order_action(first, "refuse", reason_code: "other", reason: "Private refusal")
    deadline = event.created_at + 60.months
    assert_equal [ 0, 0 ], RetentionPurge.new(deadline - Rational(1, 1_000_000)).orders(nil)
    assert_equal @buyer.id, response.reload.buyer_id
    assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
    first.reload
    assert_equal deadline, first.anonymized_at
    assert_nil first.user_id
    assert_equal [ nil, nil, nil, nil ],
      first.attributes.values_at("group_id", "weekly_offer_id", "group_delivery_id", "group_delivery_version_id")
    assert_not first.summary.key?("group_context")
    assert_nil response.reload.order_id
    assert_nil response.buyer_id
    assert first.order_events.all? { |record| record.actor_id.nil? && record.session_id.nil? && record.reason.nil? }
    assert first.order_events.all? { |record| !record.operation.key?("group_delivery_terms") && !record.operation.key?("group_delivery_proposal_id") }
    assert_equal @member.id, second_response.reload.buyer_id
    assert_equal second.id, second_response.order_id
    assert_equal version_id, second.reload.group_delivery_version_id
    assert_equal second_summary, second.summary
    assert GroupDeliveryVersion.exists?(version_id)
    assert_equal [ 0, 0 ], RetentionPurge.new(deadline).orders(nil)
  end

  test "litigation hold suspends group order anonymization until release" do
    order = submit_group_order(@buyer)
    proposal = propose_group_change
    answer_group_change(proposal, order, @buyer)
    response = proposal.group_delivery_responses.find_by!(order: order)
    event = seller_order_action(order, "refuse", reason_code: "other", reason: "Private dispute")
    hold = RetentionHold.create!(record_type: "Order", record_id: order.id, placed_by: @seller,
      placed_at: Time.current, reason: "Litigation")
    deadline = event.created_at + 60.months
    assert_equal [ 0, 1 ], RetentionPurge.new(deadline).orders(nil)
    assert_equal [ 0, 1 ], RetentionPurge.new(deadline + 1.year).orders(nil)
    assert_equal @buyer.id, order.reload.user_id
    assert_equal order.id, response.reload.order_id
    assert_equal @buyer.id, response.buyer_id
    assert order.summary.key?("group_context")
    hold.update!(released_at: deadline + 1.year)
    assert_equal [ 1, 0 ], RetentionPurge.new(deadline + 1.year).orders(nil)
    assert_nil order.reload.user_id
    assert_nil order.group_delivery_id
    assert_nil response.reload.order_id
    assert_nil response.buyer_id
    assert_equal RetentionHold::REDACTED_REASON, hold.reload.reason
  end
end
