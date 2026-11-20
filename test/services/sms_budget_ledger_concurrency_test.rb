require "test_helper"
require_relative "../support/sms_test_helper"

class SmsBudgetLedgerConcurrencyTest < ActiveSupport::TestCase
  include SmsTestHelper
  self.use_transactional_tests = false

  setup do
    setup_sms_test
    @budget_period.update!(global_limit_units: 100, user_limit_units: 100, number_limit_units: 100)
  end
  teardown { teardown_sms_test }

  test "PostgreSQL locks reserve the final available credit exactly once" do
    digest = SmsSecurity.digest(key: HMAC_KEY, value: @contact.phone_number)
    gate = Queue.new
    ready = Queue.new
    outcomes = Queue.new
    workers = 2.times.map do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          SmsBudgetLedger.reserve!(period: SmsBudgetPeriod.find(@budget_period.id), user: User.find(@user.id),
            idempotency_key: "last-credit-#{index}", phone_digest: digest, amount_units: 60)
          outcomes << :reserved
        rescue SmsBudgetLedger::LimitExceeded
          outcomes << :limited
        end
      end
    end
    2.times { ready.pop }
    2.times { gate << true }
    workers.each(&:join)

    assert_equal [ :limited, :reserved ], 2.times.map { outcomes.pop }.sort_by(&:to_s)
    assert_equal 60, SmsBudgetBucket.where(scope_kind: "global").sum(:reserved_units)
    assert_equal 1, SmsBudgetReservation.count
  ensure
    workers&.each(&:join)
  end
end
