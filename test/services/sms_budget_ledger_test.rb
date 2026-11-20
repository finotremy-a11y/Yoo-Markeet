require "test_helper"
require_relative "../support/sms_test_helper"

class SmsBudgetLedgerTest < ActiveSupport::TestCase
  include SmsTestHelper

  setup { setup_sms_test }
  teardown { teardown_sms_test }

  test "reservations are integer minor units with an explicit currency and period" do
    digest = SmsSecurity.digest(key: HMAC_KEY, value: @contact.phone_number)
    assert_raises(SmsBudgetLedger::InvalidBudget) do
      SmsBudgetLedger.reserve!(period: @budget_period, user: @user, idempotency_key: "float",
        phone_digest: digest, amount_units: 1.5)
    end
    assert_equal "USD", @budget_period.currency
    assert @budget_period.starts_at < @budget_period.ends_at
    assert_empty SmsBudgetPeriod.where(mode: "approved")
  end

  test "a repeated idempotency key returns the existing reservation without double counting" do
    digest = SmsSecurity.digest(key: HMAC_KEY, value: @contact.phone_number)
    arguments = { period: @budget_period, user: @user, idempotency_key: "budget-idempotent",
      phone_digest: digest, amount_units: 25 }

    first = SmsBudgetLedger.reserve!(**arguments)
    repeated = SmsBudgetLedger.reserve!(**arguments)

    assert_equal first.id, repeated.id
    assert_equal 25, SmsBudgetBucket.where(scope_kind: "global").sum(:reserved_units)
    assert_equal 1, SmsBudgetReservation.count
  end

  test "global user and pseudonymized number limits are independently enforced" do
    first_digest = SmsSecurity.digest(key: HMAC_KEY, value: "+33600000000")
    other_digest = SmsSecurity.digest(key: HMAC_KEY, value: "+33700000000")
    user_two = users(:two)

    user_period = build_sms_budget_period(global: 100, user: 60, number: 100)
    SmsBudgetLedger.reserve!(period: user_period, user: @user, idempotency_key: "user-1",
      phone_digest: first_digest, amount_units: 40)
    assert_raises(SmsBudgetLedger::LimitExceeded) do
      SmsBudgetLedger.reserve!(period: user_period, user: @user, idempotency_key: "user-2",
        phone_digest: other_digest, amount_units: 21)
    end

    number_period = build_sms_budget_period(global: 100, user: 100, number: 50)
    SmsBudgetLedger.reserve!(period: number_period, user: @user, idempotency_key: "number-1",
      phone_digest: first_digest, amount_units: 40)
    assert_raises(SmsBudgetLedger::LimitExceeded) do
      SmsBudgetLedger.reserve!(period: number_period, user: user_two, idempotency_key: "number-2",
        phone_digest: first_digest, amount_units: 11)
    end

    global_period = build_sms_budget_period(global: 100, user: 100, number: 100)
    SmsBudgetLedger.reserve!(period: global_period, user: @user, idempotency_key: "global-1",
      phone_digest: first_digest, amount_units: 60)
    assert_raises(SmsBudgetLedger::LimitExceeded) do
      SmsBudgetLedger.reserve!(period: global_period, user: user_two, idempotency_key: "global-2",
        phone_digest: SmsSecurity.digest(key: HMAC_KEY, value: "+33800000000"), amount_units: 41)
    end
  end

  test "a rolled back reservation leaves no buckets or reserved units" do
    digest = SmsSecurity.digest(key: HMAC_KEY, value: @contact.phone_number)

    SmsBudgetPeriod.transaction do
      SmsBudgetLedger.reserve!(period: @budget_period, user: @user, idempotency_key: "rolled-back",
        phone_digest: digest, amount_units: 25)
      raise ActiveRecord::Rollback
    end

    assert_empty SmsBudgetReservation.where(idempotency_key: "rolled-back")
    assert_empty SmsBudgetBucket.where(sms_budget_period: @budget_period)
  end

  test "approved periods require an explicit approval reference and configured caps" do
    assert_raises(ActiveRecord::RecordInvalid) do
      SmsBudgetPeriod.create!(period_key: "approved-no-ref", currency: "USD", unit_exponent: 2, mode: "approved",
        starts_at: 1.hour.ago, ends_at: 1.hour.from_now,
        global_limit_units: 100, user_limit_units: 50, number_limit_units: 25)
    end
    approved = build_sms_budget_period(mode: "approved", approval_reference: "approval-ticket-42")
    assert_equal "approval-ticket-42", approved.approval_reference
  end

  test "a test-only budget cannot be reserved in a runtime environment" do
    digest = SmsSecurity.digest(key: HMAC_KEY, value: @contact.phone_number)
    original_environment = Rails.env
    Rails.env = "production"

    assert_raises(SmsBudgetLedger::InvalidBudget) do
      SmsBudgetLedger.reserve!(period: @budget_period, user: @user, idempotency_key: "runtime-disabled",
        phone_digest: digest, amount_units: 1)
    end
    assert_equal 0, SmsBudgetReservation.count
  ensure
    Rails.env = original_environment
  end

  test "budget caps become immutable once the period is used" do
    digest = SmsSecurity.digest(key: HMAC_KEY, value: @contact.phone_number)
    SmsBudgetLedger.reserve!(period: @budget_period, user: @user, idempotency_key: "immutable-period",
      phone_digest: digest, amount_units: 1)

    assert_raises(ActiveRecord::RecordNotSaved) do
      @budget_period.update!(global_limit_units: @budget_period.global_limit_units + 1)
    end
    assert_equal 100_000, @budget_period.reload.global_limit_units
  end
end
