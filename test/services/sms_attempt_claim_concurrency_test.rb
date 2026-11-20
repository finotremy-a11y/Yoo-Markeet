require "test_helper"
require_relative "../support/sms_test_helper"

class SmsAttemptClaimConcurrencyTest < ActiveSupport::TestCase
  include SmsTestHelper
  self.use_transactional_tests = false

  setup do
    setup_sms_test
    allow_sms_delivery
    @prepared = prepare_sms_delivery
  end
  teardown do
    if @other_contact
      SmsAttempt.where(user_id: @other_contact.user_id).delete_all
      SmsBudgetReservation.where(user_id: @other_contact.user_id).delete_all
      @other_contact.destroy!
    end
    teardown_sms_test
  end

  test "only one PostgreSQL row-lock claim can reach the offline transport" do
    ready = Queue.new
    gate = Queue.new
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          @workflow.dispatch_delivery!(prepared: @prepared, body: "Votre commande est prête.",
            claimed_by: "sms_delivery_job:42")
          :sent
        rescue SmsAttemptWorkflow::DuplicateEmission
          :duplicate
        end
      end
    end
    2.times { ready.pop }
    2.times { gate << true }
    assert_equal [ :duplicate, :sent ], workers.map(&:value).sort_by(&:to_s)
    assert_equal 1, @calls.size
    assert_equal "queued", @prepared.attempt.reload.status
    assert_equal "sms_delivery_job:42", @prepared.attempt.claimed_by
  ensure
    workers&.each(&:join)
  end

  test "the last request allowance is shared across users with the same pseudonymized number" do
    other_user = users(:two)
    @other_contact = UserPhoneContact.create!(user: other_user, phone_number: @contact.phone_number)
    2.times do |index|
      @workflow.prepare_verification!(actor: @user, contact: @contact, budget_period: @budget_period,
        idempotency_key: "number-#{index}", max_cost_units: 30)
    end
    ready = Queue.new
    gate = Queue.new
    workers = [ [ @user, @contact ], [ other_user, @other_contact ] ].each_with_index.map do |(user, contact), index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          @workflow.prepare_verification!(actor: user, contact:, budget_period: @budget_period,
            idempotency_key: "last-number-#{index}", max_cost_units: 30)
          :allowed
        rescue SmsAttemptWorkflow::VerificationLimitExceeded
          :limited
        end
      end
    end
    2.times { ready.pop }
    2.times { gate << true }
    assert_equal [ :allowed, :limited ], workers.map(&:value).sort_by(&:to_s)
    assert_equal 3, SmsAttempt.where(operation: "verification_start").count
  ensure
    workers&.each(&:join)
  end

  test "concurrent approval permits only one verification check emission" do
    @response_body = verification_response("pending")
    prepared = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "concurrent-start", max_cost_units: 30)
    challenge = @workflow.start_verification!(prepared:)
    @response_body = verification_response("approved")
    ready = Queue.new
    gate = Queue.new
    workers = 2.times.map do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          @workflow.check_verification!(actor: @user, contact: @contact, verification_attempt: challenge,
            budget_period: @budget_period, idempotency_key: "concurrent-check-#{index}", code: "123456")
          :approved
        rescue SmsAttemptWorkflow::IneligibleContact
          :ineligible
        end
      end
    end
    2.times { ready.pop }
    2.times { gate << true }
    assert_equal [ :approved, :ineligible ], workers.map(&:value).sort_by(&:to_s)
    assert_equal 2, @calls.size
    assert_equal "approved", challenge.reload.status
    assert_equal 30, SmsBudgetBucket.find_by!(sms_budget_period: @budget_period, scope_kind: "global").committed_units
  ensure
    workers&.each(&:join)
  end
end
