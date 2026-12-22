require "minitest/autorun"
require "time"
require "date"
require_relative "../../app/services/invoice_draft_workflow"

class BillingB2bDeliveryPreparationGuardTest < Minitest::Test
  Note = Struct.new(:id)
  Proof = Struct.new(:actual_at, :actual_offset_seconds)

  def setup
    @allowed = Note.new(1)
    @blocked = Note.new(2)
    @start_at = Time.iso8601("2026-12-01T00:00:00Z")
    @end_at = Time.iso8601("2027-01-01T00:00:00Z")
    @gate = Class.new
    @gate.const_set(:Ineligible, Class.new(StandardError))
    @gate.define_singleton_method(:eligible!) do |note:|
      raise const_get(:Ineligible) unless note.id == 1

      Proof.new(Time.iso8601("2026-12-01T10:00:00Z"), 3600)
    end
    @gate.define_singleton_method(:eligible_batch!) do |notes:, skip_ineligible: false|
      notes.each_with_object({}) do |note, result|
        begin
          result[note.id] = eligible!(note:)
        rescue const_get(:Ineligible)
          raise unless skip_ineligible
        end
      end
    end
    InvoiceDraftWorkflow.const_set(:BillingB2bDeliveryProofWorkflow, @gate)
  end

  def teardown
    InvoiceDraftWorkflow.send(:remove_const, :BillingB2bDeliveryProofWorkflow)
  end

  def test_manual_selection_refuses_an_ineligible_note
    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:select_verified_deliveries!, [ @allowed, @blocked ], all_available: false,
        start_at: @start_at, end_at: @end_at)
    end
    assert_equal :delivery_proof_unverified, error.reason
  end

  def test_month_selection_excludes_ineligible_notes_and_rejects_an_empty_result
    notes = InvoiceDraftWorkflow.send(:select_verified_deliveries!, [ @allowed, @blocked ], all_available: true,
      start_at: @start_at, end_at: @end_at)
    assert_equal [ @allowed ], notes

    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:select_verified_deliveries!, [ @blocked ], all_available: true,
        start_at: @start_at, end_at: @end_at)
    end
    assert_equal :no_eligible_notes, error.reason
  end

  def test_selection_checks_all_notes_in_one_batch
    batches = []
    @gate.define_singleton_method(:eligible_batch!) do |notes:, skip_ineligible: false|
      batches << [ notes, skip_ineligible ]
      { 1 => Proof.new(Time.iso8601("2026-12-01T10:00:00Z"), 3600) }
    end

    notes = InvoiceDraftWorkflow.send(:select_verified_deliveries!, [ @allowed, @blocked ], all_available: true,
      start_at: @start_at, end_at: @end_at)
    assert_equal [ @allowed ], notes
    assert_equal [ [ [ @allowed, @blocked ], true ] ], batches
  end

  def test_verified_date_must_belong_to_the_requested_month
    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:verified_delivery!, @allowed,
        start_at: Time.iso8601("2026-12-01T10:00:01Z"), end_at: @end_at)
    end
    assert_equal :delivery_proof_wrong_month, error.reason
  end

  def test_month_bounds_include_the_start_and_exclude_the_end
    actual = Time.iso8601("2026-12-01T10:00:00Z")
    proof = InvoiceDraftWorkflow.send(:verified_delivery!, @allowed, start_at: actual, end_at: actual + 1)
    assert_equal actual, proof.actual_at

    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:verified_delivery!, @allowed, start_at: actual - 1, end_at: actual)
    end
    assert_equal :delivery_proof_wrong_month, error.reason
  end

  def test_missing_proof_result_is_not_treated_as_verified
    @gate.define_singleton_method(:eligible!) { |note:| nil }

    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:verified_delivery!, @allowed, start_at: @start_at, end_at: @end_at)
    end
    assert_equal :delivery_proof_unverified, error.reason
  end

  def test_test_month_selection_uses_the_proof_date_scope
    environment = Object.new
    environment.define_singleton_method(:test?) { true }
    rails = Module.new
    rails.define_singleton_method(:env) { environment }
    draft = Module.new
    bounds = [ @start_at, @end_at ]
    draft.define_singleton_method(:month_bounds) { |_date| bounds }
    @gate.define_singleton_method(:note_ids_in_period) do |start_at:, end_at:|
      [ start_at, end_at ]
    end
    scope = Object.new
    scope.define_singleton_method(:where) { |**conditions| conditions }
    InvoiceDraftWorkflow.const_set(:Rails, rails)
    InvoiceDraftWorkflow.const_set(:InvoiceDraft, draft)
    previous_flag = ENV["BILLING_B2B_DELIVERY_PROOF_TEST"]
    ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] = "1"

    assert_equal({ id: bounds }, InvoiceDraftWorkflow.sources_for_month(scope, date: Date.new(2026, 12, 1)))
  ensure
    ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] = previous_flag
    InvoiceDraftWorkflow.send(:remove_const, :Rails) if InvoiceDraftWorkflow.const_defined?(:Rails, false)
    InvoiceDraftWorkflow.send(:remove_const, :InvoiceDraft) if InvoiceDraftWorkflow.const_defined?(:InvoiceDraft, false)
  end

  def test_selection_outside_test_keeps_the_existing_recorded_date_scope
    environment = Object.new
    environment.define_singleton_method(:test?) { false }
    rails = Module.new
    rails.define_singleton_method(:env) { environment }
    draft = Module.new
    bounds = [ @start_at, @end_at ]
    draft.define_singleton_method(:month_bounds) { |_date| bounds }
    scope = Object.new
    scope.define_singleton_method(:where) { |**conditions| conditions }
    InvoiceDraftWorkflow.const_set(:Rails, rails)
    InvoiceDraftWorkflow.const_set(:InvoiceDraft, draft)

    assert_equal({ delivered_at: @start_at...@end_at },
      InvoiceDraftWorkflow.sources_for_month(scope, date: Date.new(2026, 12, 1)))
  ensure
    InvoiceDraftWorkflow.send(:remove_const, :Rails) if InvoiceDraftWorkflow.const_defined?(:Rails, false)
    InvoiceDraftWorkflow.send(:remove_const, :InvoiceDraft) if InvoiceDraftWorkflow.const_defined?(:InvoiceDraft, false)
  end
end
