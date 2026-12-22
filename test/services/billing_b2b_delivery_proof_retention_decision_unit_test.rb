require "minitest/autorun"
require_relative "../../app/services/billing_b2b_delivery_proof_retention_decision"

class BillingB2bDeliveryProofRetentionDecisionUnitTest < Minitest::Test
  def setup
    @closed_at = Time.utc(2028, 2, 29, 14, 30)
    @event = { id: 1, action: "deliver", from_status: "ready", to_status: "delivered", occurred_at: @closed_at }
  end

  def test_unbilled_proof_reaches_review_only_after_five_calendar_years
    deadline = Time.utc(2033, 2, 28, 14, 30)
    assert_equal :retain, decide(at: deadline - 1).status
    result = decide(at: deadline)
    assert_equal :review_required, result.status
    assert_equal deadline, result.order_retention_until
  end

  def test_accepted_cancellation_is_a_supported_terminal_transition
    cancellation = { action: "accept_cancellation", from_status: "accepted", to_status: "cancelled", occurred_at: @closed_at }
    assert_equal :review_required, decide(order_status: "cancelled", terminal_events: [ cancellation ]).status
  end

  def test_refusal_missing_mismatched_and_multiple_terminal_events_are_unknown
    assert_equal :unknown, decide(order_status: "refused").status
    assert_equal :unknown, decide(terminal_events: []).status
    assert_equal :unknown, decide(terminal_events: [ @event.merge(to_status: "cancelled") ]).status
    assert_equal :unknown, decide(terminal_events: [ @event.merge(from_status: "submitted") ]).status
    assert_equal :unknown, decide(note_event_id: 2).status
    assert_equal :unknown, decide(terminal_events: [ @event.merge(id: nil) ]).status
    assert_equal :unknown, decide(anonymized_at: @closed_at - 1).status
    assert_equal :unknown, decide(anonymized_at: Time.utc(2041, 1, 1)).status
    assert_equal :unknown, decide(terminal_events: [ @event, @event ]).status
    assert_equal :unknown, decide(at: @closed_at - 1).status
  end

  def test_invoice_requires_a_known_deadline_and_cannot_shorten_order_retention
    assert_equal :unknown, decide(invoice_state: :unknown).status
    assert_equal :unknown, decide(invoice_state: :issued, invoice_until: nil).status
    assert_equal :unknown, decide(invoice_state: :none, invoice_until: Date.new(2029, 1, 1)).status
    assert_equal :retain, decide(invoice_state: :issued, invoice_until: Date.new(2040, 1, 2)).status
    assert_equal :review_required, decide(invoice_state: :issued, invoice_until: Date.new(2039, 1, 1)).status
    assert_equal :retain, decide(invoice_state: :issued, invoice_until: Date.new(2029, 1, 1),
      at: Time.utc(2030, 1, 1)).status
  end

  def test_invoice_links_and_markers_are_classified_conservatively
    classifier = BillingB2bDeliveryProofRetentionDecision
    assert_equal :none, classifier.invoice_state(link_document_ids: [], marker_present: false, marker_document_id: nil)
    assert_equal :unknown, classifier.invoice_state(link_document_ids: [ 4 ], marker_present: false, marker_document_id: nil)
    assert_equal :unknown, classifier.invoice_state(link_document_ids: [], marker_present: true, marker_document_id: 4)
    assert_equal :unknown, classifier.invoice_state(link_document_ids: [ 4 ], marker_present: true, marker_document_id: 5)
    assert_equal :unknown, classifier.invoice_state(link_document_ids: [ 4, 4 ], marker_present: true, marker_document_id: 4)
    assert_equal :unknown, classifier.invoice_state(link_document_ids: [], marker_present: true, marker_document_id: nil)
    assert_equal :unknown, classifier.invoice_state(link_document_ids: [], marker_present: false, marker_document_id: 4)
    assert_equal :issued, classifier.invoice_state(link_document_ids: [ 4 ], marker_present: true, marker_document_id: 4)
  end

  def test_contestation_and_order_hold_are_independent_blockers
    assert_equal :contested, decide(contested: true).status
    assert_equal :held, decide(held: true).status
    assert_equal :held_and_contested, decide(contested: true, held: true).status
    assert_equal :unknown, decide(contested: nil).status
  end

  private
    def decide(**changes)
      at = changes.fetch(:at, Time.utc(2040, 1, 1))
      arguments = {
        order_status: "delivered", terminal_events: [ @event ], note_event_id: 1, anonymized_at: nil,
        invoice_state: :none, invoice_until: nil,
        held: false, contested: false, at:, today: at.to_date
      }.merge(changes)
      BillingB2bDeliveryProofRetentionDecision.call(**arguments)
    end
end
