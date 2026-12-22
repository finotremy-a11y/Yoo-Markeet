require_relative "billing_document_pdf_v4_test"
require_relative "billing_eligibility_review_submission_test"
require_relative "billing_eligibility_decision_workflow_test"
require_relative "billing_local_simulation_test"
require_relative "billing_pg_restore_exercise"
require_relative "billing_workflow_archive_exercise"
require_relative "billing_definitive_original_workflow_exercise"

class BillingTestInheritanceTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  FIXTURES = [
    BillingWorkflowFixtures, BillingEmailLabFixtures, BillingResendLabFixtures,
    BillingIncidentFixtures, BillingDeliveryReconciliationWorkflowFixtures,
    BillingExecutionWorkflowFixtures, BillingPgFileLabFixtures
  ].freeze

  SCENARIOS = [
    BillingWorkflowTest, BillingEmailLabTest, BillingResendLabTest, BillingIncidentTest,
    BillingDeliveryReconciliationWorkflowTest, BillingExecutionWorkflowTest,
    BillingCreditSimulationWorkflowTest, BillingLocalSimulationTest, BillingPgFileLabTest,
    BillingPgRestoreSeedTest, BillingPgRestoreRegistrySeedTest, BillingDocumentPdfV4Test,
    BillingEligibilityReviewSubmissionTest, BillingEligibilityDecisionWorkflowTest,
    BillingWorkflowArchiveExercise, BillingDefinitiveOriginalWorkflowExercise
  ].freeze

  test "fixture classes do not run and scenario classes run their own tests" do
    FIXTURES.each do |fixture|
      assert_empty fixture.runnable_methods, fixture.name
      assert_empty fixture.public_instance_methods(false).grep(/^test_/), fixture.name
    end
    SCENARIOS.each do |scenario|
      own_tests = scenario.public_instance_methods(false).grep(/^test_/).map(&:to_s).sort
      assert_not_empty own_tests, scenario.name
      assert_equal own_tests, scenario.runnable_methods.sort, scenario.name
      assert_not scenario.use_transactional_tests, scenario.name
    end
  end

  test "concurrent workflow transaction exemptions remain on the scenario class" do
    %w[
      test_simultaneous_credit_retries_consume_one_number
      test_one_legal_issuer_serializes_numbers_across_two_shops
      test_concurrent_distinct_credits_cannot_exceed_an_original_line
      test_concurrent_credits_freeze_successive_reduced_amounts
      test_concurrent_fee_credits_cannot_exceed_the_original_fee
      test_owner_sessions_revoked_while_invoice_and_credit_wait_are_denied
    ].each do |name|
      assert BillingWorkflowTest.uses_transaction?(name), name
    end
  end

  test "issuer worker cleanup waits for every worker and raises its failure" do
    start = Queue.new
    completed = Queue.new
    workers = [
      Thread.new { start.pop; raise Minitest::Assertion, "worker failure" },
      Thread.new { start.pop; sleep 0.05; completed << true }
    ]
    workers.each { |worker| worker.report_on_exception = false }

    error = assert_raises(Minitest::Assertion) do
      BillingWorkflowTest.new("test_one_legal_issuer_serializes_numbers_across_two_shops")
        .await_issuer_workers(workers, start:, active_error: nil)
    end
    assert_equal "worker failure", error.message
    assert_equal true, completed.pop(true)
    assert workers.none?(&:alive?)
  end

  test "issuer worker cleanup bounds deadlocks and reports other worker failures" do
    ready = Queue.new
    stopped = Queue.new
    blocked = Queue.new
    workers = [
      Thread.new do
        begin
          ready << true
          blocked.pop
        ensure
          stopped << true
        end
      end,
      Thread.new { raise Minitest::Assertion, "other worker failure" }
    ]
    workers.each { |worker| worker.report_on_exception = false }
    ready.pop

    _, stderr = capture_io do
      error = assert_raises(Timeout::Error) do
        BillingWorkflowTest.new("test_one_legal_issuer_serializes_numbers_across_two_shops")
          .await_issuer_workers(workers, start: nil, active_error: nil, timeout: 0.05, shutdown_timeout: 2)
      end
      assert_includes error.message, "Timed out waiting for issuer worker 1"
    end
    assert_includes stderr, "other worker failure"
    assert_equal true, stopped.pop(true)
    assert workers.none?(&:alive?)
  end

  test "issuer worker cleanup reports timeout without replacing an active failure" do
    ready = Queue.new
    blocked = Queue.new
    worker = Thread.new { ready << true; blocked.pop }
    ready.pop

    _, stderr = capture_io do
      error = assert_raises(RuntimeError) do
        begin
          raise "original failure"
        ensure
          BillingWorkflowTest.new("test_one_legal_issuer_serializes_numbers_across_two_shops")
            .await_issuer_workers([ worker ], start: nil, active_error: $!, timeout: 0.05, shutdown_timeout: 2)
        end
      end
      assert_equal "original failure", error.message
    end
    assert_includes stderr, "Timed out waiting for issuer worker 1"
    assert_not worker.alive?
  end
end
