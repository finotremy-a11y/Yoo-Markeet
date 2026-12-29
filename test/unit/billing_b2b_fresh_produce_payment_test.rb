require "minitest/autorun"
require "active_support"
require "active_support/core_ext/enumerable"
require "active_support/core_ext/hash"
require_relative "../../app/services/billing_fresh_produce_due_date"
require_relative "../../app/services/billing_b2b_fresh_produce_payment"
require_relative "../../app/services/billing_workflow"

class BillingB2bFreshProducePaymentTest < Minitest::Test
  def delivery(id, time, contract: { kind: "none", due_on: nil, confirmed: true, reference: "Synthetic contract" })
    instant = Time.iso8601(time)
    {
      note_id: id, actual_at: instant.getutc, actual_offset_seconds: instant.utc_offset,
      location: { zone: "Europe/Paris", territory: "metropolitan_france", confirmed: true, reference: "Synthetic location" },
      eligibility: { confirmed: true, reference: "Synthetic goods" }, contract:
    }
  end

  def calculate(deliveries:, issued_at: Time.iso8601("2026-12-22T10:00:00+01:00"),
      fiscal_year: { starts_on: Date.new(2026, 1, 1), confirmed: true, reference: "Synthetic fiscal year" },
      late_approval: nil)
    BillingB2bFreshProducePayment.call(deliveries:, issued_at:, fiscal_year:, late_approval:, actor_id: 7)
  end

  def preview(deliveries:, issued_at: Time.iso8601("2026-12-22T10:00:00+01:00"),
      fiscal_year: { starts_on: Date.new(2026, 1, 1), confirmed: true, reference: "Synthetic fiscal year" })
    BillingB2bFreshProducePayment.preview(deliveries:, issued_at:, fiscal_year:)
  end

  def test_preview_calculates_legal_and_contractual_overdue_without_approval
    contract = { kind: "date", due_on: Date.new(2026, 12, 20), confirmed: true, reference: "Synthetic agreed date" }
    scenarios = [
      [ delivery(1, "2026-11-05T10:00:00+01:00"), "2026-12-10", nil, :legal_deadline_approval_required ],
      [ delivery(2, "2026-12-05T10:00:00+01:00", contract:), "2027-01-09", "2026-12-20",
        :contractual_deadline_approval_required ]
    ]

    scenarios.each do |entry, legal_due_on, contract_due_on, error_code|
      result = preview(deliveries: [ entry ])
      assert_instance_of BillingB2bFreshProducePayment::Result, result
      assert_equal Date.new(2026, 12, 22), result.due_on
      assert result.payable_on_receipt
      assert_nil result.late_approval
      assert_equal legal_due_on, result.deadlines.first.fetch("legal_due_on")
      if contract_due_on
        assert_equal contract_due_on, result.deadlines.first.fetch("contract_due_on")
      else
        assert_nil result.deadlines.first.fetch("contract_due_on")
      end
      assert_equal error_code, assert_raises(BillingB2bFreshProducePayment::Invalid) { calculate(deliveries: [ entry ]) }.code

      approved = calculate(deliveries: [ entry ], late_approval: { confirmed: true, reason: "Synthetic delay" })
      assert_equal approved.with(late_approval: nil), result
    end
  end

  def test_preview_validates_required_data_and_underlying_calculation
    valid = delivery(1, "2026-12-10T10:00:00+01:00")
    [
      [ { deliveries: nil }, :invalid_deliveries ],
      [ { deliveries: [ valid ], issued_at: nil }, :invalid_issuance_time ],
      [ { deliveries: [ valid ], fiscal_year: nil }, :unknown_fiscal_year ],
      [ { deliveries: [ valid.except(:location) ] }, :invalid_delivery ],
      [ { deliveries: [ valid.merge(eligibility: nil) ] }, :unverified_eligibility ],
      [ { deliveries: [ valid.merge(contract: nil) ] }, :unknown_contract_due_date ],
      [ { deliveries: [ valid, valid ] }, :duplicate_note ]
    ].each do |arguments, expected|
      assert_equal expected, assert_raises(BillingB2bFreshProducePayment::Invalid) { preview(**arguments) }.code
    end
  end

  def test_call_still_validates_actor_before_delivery_data_and_rejects_unexpected_approval
    valid = delivery(1, "2026-12-10T10:00:00+01:00")
    issued_at = Time.iso8601("2026-12-22T10:00:00+01:00")
    fiscal_year = { starts_on: Date.new(2026, 1, 1), confirmed: true, reference: "Synthetic fiscal year" }
    error = assert_raises(BillingB2bFreshProducePayment::Invalid) do
      BillingB2bFreshProducePayment.call(deliveries: nil, issued_at:, fiscal_year:, late_approval: nil, actor_id: nil)
    end
    assert_equal :invalid_actor, error.code
    error = assert_raises(BillingB2bFreshProducePayment::Invalid) do
      BillingB2bFreshProducePayment.call(deliveries: nil, issued_at: nil, fiscal_year:, late_approval: nil, actor_id: nil)
    end
    assert_equal :invalid_issuance_time, error.code
    assert_equal :unexpected_late_approval, assert_raises(BillingB2bFreshProducePayment::Invalid) {
      calculate(deliveries: [ valid ], late_approval: { confirmed: true, reason: "Synthetic delay" })
    }.code
    assert_equal calculate(deliveries: [ valid ]), preview(deliveries: [ valid ])
  end

  def test_late_invoice_preserves_each_legal_deadline_and_requires_audited_approval
    deliveries = [
      delivery(1, "2026-11-05T10:00:00+01:00"),
      delivery(2, "2026-11-18T10:00:00+01:00"),
      delivery(3, "2026-11-25T10:00:00+01:00")
    ]
    error = assert_raises(BillingB2bFreshProducePayment::Invalid) { calculate(deliveries:) }
    assert_equal :legal_deadline_approval_required, error.code
    [ { confirmed: false, reason: "Synthetic delay" }, { confirmed: true, reason: " " } ].each do |approval|
      error = assert_raises(BillingB2bFreshProducePayment::Invalid) { calculate(deliveries:, late_approval: approval) }
      assert_equal :legal_deadline_approval_required, error.code
    end
    result = calculate(deliveries:, late_approval: { confirmed: true, reason: "Synthetic late issuance" })

    assert_equal Date.new(2026, 12, 22), result.issued_on
    assert_equal "2026-12-22T10:00:00.000000+01:00", result.issued_at
    assert_equal result.issued_on, result.due_on
    assert result.payable_on_receipt
    assert_equal %w[2026-12-10 2026-12-20 2026-12-30], result.deadlines.map { |d| d.fetch("legal_due_on") }
    assert_equal %w[2026-12-10 2026-12-20 2026-12-30], result.deadlines.map { |d| d.fetch("initial_due_on") }
    assert_equal 7, result.late_approval.fetch("confirmed_by_id")
    assert_equal "Synthetic late issuance", result.late_approval.fetch("reason")
    assert_equal "2026-12-22T10:00:00.000000+01:00", result.late_approval.fetch("confirmed_at")
    assert_empty result.accounting_notice.fetch("prior_exercise_note_ids")
  end

  def test_shorter_contract_is_preserved_and_already_due_contract_requires_approval
    contract = { kind: "date", due_on: Date.new(2026, 12, 20), confirmed: true, reference: "Synthetic agreed date" }
    deliveries = [ delivery(1, "2026-12-05T10:00:00+01:00", contract:) ]
    assert_equal :contractual_deadline_approval_required,
      assert_raises(BillingB2bFreshProducePayment::Invalid) { calculate(deliveries:) }.code
    assert_equal :contractual_deadline_approval_required,
      assert_raises(BillingB2bFreshProducePayment::Invalid) {
        calculate(deliveries:, late_approval: { confirmed: true, reason: " " })
      }.code
    result = calculate(deliveries:, late_approval: { confirmed: true, reason: "Synthetic delay" })
    deadline = result.deadlines.fetch(0)

    assert_equal "2027-01-09", deadline.fetch("legal_due_on")
    assert_equal "2026-12-20", deadline.fetch("contract_due_on")
    assert_equal "2026-12-20", deadline.fetch("initial_due_on")
    assert_equal Date.new(2026, 12, 22), result.due_on
    assert result.payable_on_receipt
    assert_equal 7, result.late_approval.fetch("confirmed_by_id")
  end

  def test_legal_deadline_takes_precedence_over_an_earlier_contractual_deadline
    contract = { kind: "date", due_on: Date.new(2026, 12, 1), confirmed: true, reference: "Synthetic agreed date" }
    deliveries = [
      delivery(1, "2026-11-25T10:00:00+01:00", contract:),
      delivery(2, "2026-11-05T10:00:00+01:00")
    ]
    assert_equal :legal_deadline_approval_required,
      assert_raises(BillingB2bFreshProducePayment::Invalid) { calculate(deliveries:) }.code
  end

  def test_a_deadline_equal_to_the_issuance_date_is_not_overdue
    contract = { kind: "date", due_on: Date.new(2026, 12, 22), confirmed: true, reference: "Synthetic agreed date" }
    result = calculate(deliveries: [ delivery(1, "2026-12-05T10:00:00+01:00", contract:) ])
    assert_equal Date.new(2026, 12, 22), result.due_on
    refute result.payable_on_receipt
    assert_nil result.late_approval

    older_contract = contract.merge(due_on: Date.new(2026, 12, 1))
    delivery = delivery(1, "2026-11-15T10:00:00+01:00", contract: older_contract)
    assert_equal :contractual_deadline_approval_required,
      assert_raises(BillingB2bFreshProducePayment::Invalid) {
        calculate(deliveries: [ delivery ], issued_at: Time.iso8601("2026-12-20T10:00:00+01:00"))
      }.code
  end

  def test_future_due_date_and_prior_exercise_are_not_guessed
    result = calculate(deliveries: [ delivery(1, "2026-12-10T10:00:00+01:00") ],
      issued_at: Time.iso8601("2027-01-02T10:00:00+01:00"),
      fiscal_year: { starts_on: Date.new(2027, 1, 1), confirmed: true, reference: "Synthetic fiscal year" })

    assert_equal Date.new(2027, 1, 9), result.due_on
    refute result.payable_on_receipt
    assert_nil result.late_approval
    assert_equal [ 1 ], result.accounting_notice.fetch("prior_exercise_note_ids")
  end

  def test_missing_confirmation_or_unreliable_zone_is_rejected
    valid = delivery(1, "2026-12-10T10:00:00+01:00")
    invalid = [
      [ valid.merge(contract: valid[:contract].merge(confirmed: false)), :unknown_contract_due_date ],
      [ valid.merge(contract: valid[:contract].merge(kind: "none", due_on: Date.new(2026, 12, 1))),
        :unknown_contract_due_date ],
      [ valid.merge(location: valid[:location].merge(confirmed: false)), :unverified_delivery_zone ],
      [ valid.merge(location: valid[:location].merge(territory: "unknown")), :unverified_delivery_zone ],
      [ valid.merge(actual_offset_seconds: 0), :unverified_delivery_zone ],
      [ valid.merge(eligibility: valid[:eligibility].merge(reference: " ")), :unverified_eligibility ]
    ]
    invalid.each do |entry, expected|
      assert_equal expected, assert_raises(BillingB2bFreshProducePayment::Invalid) { calculate(deliveries: [ entry ]) }.code
    end
    assert_equal :unknown_fiscal_year, assert_raises(BillingB2bFreshProducePayment::Invalid) {
      calculate(deliveries: [ valid ], fiscal_year: nil)
    }.code
  end

  def test_paris_daylight_offset_and_delivery_month_are_checked
    delivery = delivery(1, "2026-03-29T03:30:00+02:00")
    result = calculate(deliveries: [ delivery ], issued_at: Time.iso8601("2026-04-01T10:00:00+02:00"))
    assert_equal "2026-03-29", result.deadlines.fetch(0).fetch("delivered_on")

    error = assert_raises(BillingB2bFreshProducePayment::Invalid) do
      calculate(deliveries: [ delivery.merge(actual_offset_seconds: 3600) ],
        issued_at: Time.iso8601("2026-04-01T10:00:00+02:00"))
    end
    assert_equal :unverified_delivery_zone, error.code
  end

  def test_workflow_adapter_uses_the_frozen_delivery_time_and_requires_unique_notes
    details = {
      fresh_produce: {
        deliveries: [ {
          note_id: 1,
          location: { zone: "Europe/Paris", territory: "metropolitan_france", confirmed: true, reference: "Synthetic location" },
          eligibility: { confirmed: true, reference: "Synthetic goods" },
          contract: { kind: "none", due_on: nil, confirmed: true, reference: "Synthetic contract" }
        } ],
        fiscal_year: { starts_on: "2026-01-01", confirmed: true, reference: "Synthetic fiscal year" },
        late_approval: nil
      }
    }
    deliveries = [ { "note_id" => 1, "delivered_at" => "2026-12-10T10:00:00+01:00" } ]
    result = BillingWorkflow.send(:fresh_produce_payment!, details:, deliveries:,
      issued_at: Time.iso8601("2026-12-22T10:00:00+01:00"), actor_id: 7)
    assert_equal "2026-12-10", result.deadlines.first.fetch("delivered_on")
    assert_equal Date.new(2027, 1, 9), result.due_on

    details[:fresh_produce][:deliveries].first[:contract][:confirmed] = false
    error = assert_raises(BillingWorkflow::Invalid) do
      BillingWorkflow.send(:fresh_produce_payment!, details:, deliveries:,
        issued_at: Time.iso8601("2026-12-22T10:00:00+01:00"), actor_id: 7)
    end
    assert_equal :unknown_contract_due_date, error.code
    details[:fresh_produce][:deliveries].first[:contract][:confirmed] = true
    details[:fresh_produce][:deliveries] *= 2
    error = assert_raises(BillingWorkflow::Invalid) do
      BillingWorkflow.send(:fresh_produce_payment!, details:, deliveries: deliveries * 2,
        issued_at: Time.iso8601("2026-12-22T10:00:00+01:00"), actor_id: 7)
    end
    assert_equal :duplicate_note, error.code
  end
end
