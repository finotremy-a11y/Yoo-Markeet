require "minitest/autorun"
require "time"
require_relative "../../app/services/billing_workflow"

class BillingB2bDeliveryIssuanceGuardTest < Minitest::Test
  Note = Struct.new(:id)
  Proof = Struct.new(:actual_at, :actual_offset_seconds)

  def setup
    @note = Note.new(7)
    @proof = Proof.new(Time.iso8601("2026-12-01T10:00:00Z"), 3600)
    @gate = Class.new
    @gate.const_set(:Ineligible, Class.new(StandardError))
    @gate.singleton_class.attr_accessor :proof, :calls
    @gate.define_singleton_method(:eligible!) do |note:|
      calls << note
      raise const_get(:Ineligible) unless note.id == 7 && proof

      proof
    end
    @gate.define_singleton_method(:eligible_batch!) do |notes:|
      notes.to_h { |note| [ note.id, eligible!(note:) ] }
    end
    @gate.proof = @proof
    @gate.calls = []
    BillingWorkflow.const_set(:BillingB2bDeliveryProofWorkflow, @gate)
  end

  def teardown
    BillingWorkflow.send(:remove_const, :BillingB2bDeliveryProofWorkflow)
  end

  def deliveries(time = "2026-12-01T11:00:00+01:00")
    [ { "note_id" => @note.id, "delivered_at" => time } ]
  end

  def test_accepts_the_verified_instant_and_original_offset
    BillingWorkflow.send(:verify_delivery_proofs!, notes: [ @note ], deliveries: deliveries)
    assert_equal [ @note ], @gate.calls
  end

  def test_rejects_an_ineligible_proof
    @gate.proof = nil

    error = assert_raises(BillingWorkflow::Invalid) do
      BillingWorkflow.send(:verify_delivery_proofs!, notes: [ @note ], deliveries: deliveries)
    end
    assert_equal :delivery_proof_unverified, error.code
  end

  def test_ineligible_proof_is_rejected_before_number_allocation
    @gate.proof = nil
    allocated = false
    with_allocation(->(_issuer_id) { allocated = true }) do
      assert_raises(BillingWorkflow::Invalid) do
        BillingWorkflow.send(:take_number_for_verified_deliveries!,
          issuer_id: 3, notes: [ @note ], deliveries: deliveries)
      end
    end
    refute allocated
  end

  def test_a_missing_proof_result_is_not_treated_as_verified
    @gate.define_singleton_method(:eligible!) { |note:| nil }

    error = assert_raises(BillingWorkflow::Invalid) do
      BillingWorkflow.send(:verify_delivery_proofs!, notes: [ @note ], deliveries: deliveries)
    end
    assert_equal :delivery_proof_unverified, error.code
  end

  def test_verified_proof_allows_number_allocation
    allocated_to = nil
    with_allocation(->(issuer_id) { allocated_to = issuer_id; 42 }) do
      number = BillingWorkflow.send(:take_number_for_verified_deliveries!,
        issuer_id: 3, notes: [ @note ], deliveries: deliveries)
      assert_equal 42, number
    end
    assert_equal 3, allocated_to
  end

  def test_rejects_a_different_instant_offset_or_missing_source
    [ deliveries("2026-12-01T11:01:00+01:00"), deliveries("2026-12-01T10:00:00Z"), [] ].each do |data|
      error = assert_raises(BillingWorkflow::Invalid) do
        BillingWorkflow.send(:verify_delivery_proofs!, notes: [ @note ], deliveries: data)
      end
      assert_equal :source_mismatch, error.code
    end
  end

  private
    def with_allocation(allocator)
      original = BillingWorkflow.method(:take_number!)
      BillingWorkflow.define_singleton_method(:take_number!, &allocator)
      yield
    ensure
      BillingWorkflow.define_singleton_method(:take_number!, original)
      BillingWorkflow.singleton_class.send(:private, :take_number!)
    end
end
