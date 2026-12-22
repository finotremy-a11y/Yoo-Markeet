require "minitest/autorun"
require_relative "../../lib/billing_b2b_delivery_customer"

class BillingB2bDeliveryCustomerTest < Minitest::Test
  def setup
    @note = { "professional" => { "customer_id" => 17, "name" => "Épicerie synthétique" } }
    @order = { "professional" => { "customer_id" => 17, "name" => "Épicerie synthétique" } }
  end

  def test_returns_exact_historical_name_without_looking_up_the_current_customer
    assert_equal "Épicerie synthétique", name!
    assert BillingB2bDeliveryCustomer.present_in_pdf_text?(
      text: "DOCUMENT TEST\nCUSTOMER Épicerie\nsynthétique\nDELIVERY 2024-12-31\nSIGNATURE FICTIVE TEST", name: name!)
    refute BillingB2bDeliveryCustomer.present_in_pdf_text?(
      text: "DOCUMENT TEST\nCUSTOMER Autre client\nDELIVERY 2024-12-31\nSIGNATURE FICTIVE TEST", name: name!)
    refute BillingB2bDeliveryCustomer.present_in_pdf_text?(
      text: "CUSTOMER Épicerie synthétique supplémentaire DELIVERY 2024-12-31", name: name!)
  end

  def test_refuses_missing_foreign_or_conflicting_snapshot_identity
    [ nil, {}, { "professional" => {} },
      { "professional" => { "customer_id" => 18, "name" => "Épicerie synthétique" } },
      { "professional" => { "customer_id" => 17.0, "name" => "Épicerie synthétique" } },
      { "professional" => { "customer_id" => "17", "name" => "Épicerie synthétique" } },
      { "professional" => { "customer_id" => 17, "name" => "Autre client" } } ].each do |snapshot|
      assert_raises(BillingB2bDeliveryCustomer::Invalid) { name!(note: snapshot) }
      assert_raises(BillingB2bDeliveryCustomer::Invalid) { name!(order: snapshot) }
    end
    assert_raises(BillingB2bDeliveryCustomer::Invalid) { name!(note_id: nil) }
    assert_raises(BillingB2bDeliveryCustomer::Invalid) { name!(order_id: 18) }
  end

  def test_refuses_ambiguous_or_unrenderable_control_names
    [ "", "  ", "\u00a0", "client\nTEST", "client\u200bTEST", "x" * 201, nil ].each do |value|
      snapshot = { "professional" => { "customer_id" => 17, "name" => value } }
      assert_raises(BillingB2bDeliveryCustomer::Invalid) { name!(note: snapshot, order: snapshot) }
    end
  end

  def test_refuses_non_utf8_name_and_pdf_text
    invalid = "\xff".b
    snapshot = { "professional" => { "customer_id" => 17, "name" => invalid } }
    assert_raises(BillingB2bDeliveryCustomer::Invalid) { name!(note: snapshot, order: snapshot) }
    refute BillingB2bDeliveryCustomer.present_in_pdf_text?(text: invalid, name: "Synthetic")
  end

  def test_accepts_a_name_wrapped_inside_a_long_word_without_accepting_other_names
    name = "X" * 200
    text = "CUSTOMER\n#{'X' * 100}\n#{'X' * 100}\nDELIVERY 2024-12-31"
    assert BillingB2bDeliveryCustomer.present_in_pdf_text?(text:, name:)
    refute BillingB2bDeliveryCustomer.present_in_pdf_text?(text:, name: "X" * 199)
    refute BillingB2bDeliveryCustomer.present_in_pdf_text?(text: "CUSTOMER\nACME\nDELIVERY date", name: "A CME")
    assert BillingB2bDeliveryCustomer.present_in_pdf_text?(
      text: "CUSTOMER Épicerie\nsynthétique\nDELIVERY date", name: "Épicerie synthétique")
  end

  private
    def name!(note: @note, order: @order, note_id: 17, order_id: 17)
      BillingB2bDeliveryCustomer.name!(note_snapshot: note, order_summary: order,
        note_customer_id: note_id, order_customer_id: order_id)
    end
end
