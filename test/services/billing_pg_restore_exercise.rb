require_relative "billing_pg_file_lab_exercise"
require_relative "billing_execution_workflow_test"

class BillingPgRestoreSeedTest < BillingPgFileLabFixtures
  test "pg restore seed" do
    result = issue_file(key: "5cd08a27-6b26-40e9-ae14-8dfd030c881a") { "\x00synthetic\xFF".b }
    assert_equal "\x00synthetic\xFF".b, context { BillingPgFileLab.read!(document: result.document, kind: "synthetic_payload") }
  end
end

class BillingPgRestoreRegistrySeedTest < BillingExecutionWorkflowFixtures
  def setup
    skip "Requires the private restore seed" unless ENV["BILLING_PG_RESTORE_SEED"] == "1" && ENV["BILLING_ISOLATED_TEST"] == "1"
    raise "Unexpected restore seed database" unless ActiveRecord::Base.connection.select_value("SELECT current_database()") == "isolated_billing_test"
    raise "Unexpected restore seed role" unless ActiveRecord::Base.connection.select_value("SELECT current_user") == "billing_app"

    @restore_setup_started = true
    super
  end

  def teardown
    super if @restore_setup_started
  end

  test "pg restore seed registry" do
    @delivery = register_original
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    incident = start_eligibility_cycle(failure)
    review = submit_eligibility_review(incident)
    decision = decide_eligibility(incident, review)
    retry_request = register_retry(key: "5cd08a27-6b26-40e9-ae14-8dfd030c881b")

    context do
      authorization = BillingExecutionAuthorization.find_by!(billing_email_delivery: retry_request)
      assert_equal @delivery.id, authorization.predecessor_delivery_id
      assert_equal decision.id, authorization.billing_execution_eligibility_evidences.sole.billing_eligibility_decision_id
      assert_equal 1, authorization.billing_execution_evidences.count
      assert BillingLocalSimulation.exists?(billing_execution_authorization: authorization, billing_email_delivery: retry_request)
    end
  end
end

class BillingPgRestoreVerificationTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  self.use_transactional_tests = false

  test "pg restore verifies original bytes digest and SQL guard" do
    skip "Requires the private restored database" unless ENV["BILLING_PG_RESTORED"] == "1" && ENV["BILLING_ISOLATED_TEST"] == "1"

    ActsAsTenant.without_tenant do
      document = BillingDocument.find_by!(request_key: "5cd08a27-6b26-40e9-ae14-8dfd030c881a")
      file = BillingDocumentFile.find_by!(billing_document_id: document.id, kind: "synthetic_payload")
      bytes = "\x00synthetic\xFF".b
      assert_equal bytes, file.content
      assert_equal bytes.bytesize, file.byte_size
      assert_equal Digest::SHA256.hexdigest(bytes), file.sha256
      assert_raises(ActiveRecord::StatementInvalid) { file.update_columns(content: "altered") }
      assert_raises(ActiveRecord::StatementInvalid) { file.delete }
      assert_equal bytes, file.reload.content
    end
  end

  test "pg restore verifies registry links and database protections" do
    skip "Requires the private restored database" unless ENV["BILLING_PG_RESTORED"] == "1" && ENV["BILLING_ISOLATED_TEST"] == "1"

    connection = ActiveRecord::Base.connection
    assert_equal "isolated_billing_restored", connection.select_value("SELECT current_database()")
    assert_equal "billing_app", connection.select_value("SELECT current_user")
    assert_not connection.select_value("SELECT rolsuper FROM pg_roles WHERE rolname = current_user")
    assert_equal 0, connection.select_value(<<~SQL).to_i
      SELECT count(*) FROM pg_class
      WHERE relnamespace = 'public'::regnamespace AND relowner = current_user::regrole
        AND relname IN ('billing_execution_authorizations', 'billing_execution_evidences',
          'billing_execution_eligibility_evidences', 'billing_local_simulations')
    SQL

    ActsAsTenant.without_tenant do
      request = BillingEmailDelivery.find_by!(request_key: "5cd08a27-6b26-40e9-ae14-8dfd030c881b")
      authorization = BillingExecutionAuthorization.find_by!(billing_email_delivery: request)
      predecessor = BillingEmailDelivery.find(authorization.predecessor_delivery_id)
      reconciliation_link = authorization.billing_execution_evidences.sole
      eligibility_link = authorization.billing_execution_eligibility_evidences.sole
      reconciliation = reconciliation_link.billing_delivery_reconciliation
      decision = eligibility_link.billing_eligibility_decision
      review = decision.billing_eligibility_review
      simulation = BillingLocalSimulation.find_by!(billing_execution_authorization: authorization)

      assert_equal "pending", request.status
      assert_equal "blocked", predecessor.status
      assert_equal request.shop_id, predecessor.shop_id
      assert_equal request.billing_document_id, predecessor.billing_document_id
      assert_equal predecessor.billing_document_file_id, request.billing_document_file_id
      assert_equal "synthetic_original_pdf", request.billing_document_file.kind
      assert_equal [ request.shop_id, request.billing_document_id, request.id ],
        [ simulation.shop_id, simulation.billing_document_id, simulation.billing_email_delivery_id ]
      assert_equal [ request.shop_id, request.billing_document_id, predecessor.id, "not_sent" ],
        [ reconciliation_link.shop_id, reconciliation_link.billing_document_id, reconciliation.billing_email_delivery_id, reconciliation.outcome ]
      assert_equal predecessor.id, reconciliation_link.billing_email_delivery_id
      assert_equal reconciliation.decided_at, reconciliation.billing_incident.resolved_at
      assert_equal [ request.shop_id, request.billing_document_id, predecessor.id, "approved" ],
        [ eligibility_link.shop_id, eligibility_link.billing_document_id, eligibility_link.billing_email_delivery_id, decision.outcome ]
      assert_equal eligibility_link.billing_incident_id, decision.billing_incident_id
      assert_equal eligibility_link.billing_incident_id, review.billing_incident_id
      assert_equal decision.decided_at, eligibility_link.billing_incident.resolved_at
      assert_equal request.recipient_digest, review.recipient_digest
      assert_equal request.eligibility, review.declaration
      assert_nil request.resend_email_id

      [ authorization, reconciliation_link, eligibility_link, simulation, reconciliation, decision, review ].each do |record|
        original = record.attributes
        [ -> { record.update_columns(created_at: record.created_at + 1.second) }, -> { record.delete } ].each do |operation|
          error = assert_raises(ActiveRecord::StatementInvalid, &operation)
          assert_equal "55000", error.cause.result.error_field(PG::Result::PG_DIAG_SQLSTATE)
        end
        assert_equal original, record.reload.attributes
      end

      [ authorization, reconciliation_link, eligibility_link, simulation ].each do |record|
        assert_raises(ActiveRecord::RecordNotUnique) { record.class.insert_all!([ record.attributes.except("id") ]) }
      end

      BillingEmailDelivery.transaction do
        attributes = request.attributes.except("id").merge("request_key" => SecureRandom.uuid, "correlation_id" => SecureRandom.uuid)
        first = BillingEmailDelivery.create!(attributes)
        second = BillingEmailDelivery.create!(attributes.merge("request_key" => SecureRandom.uuid, "correlation_id" => SecureRandom.uuid))
        fresh_authorization = BillingExecutionAuthorization.create!(shop_id: request.shop_id,
          billing_document_id: request.billing_document_id, billing_email_delivery_id: first.id)

        assert_foreign_key "fk_billing_local_simulation_authorization" do
          BillingLocalSimulation.insert_all!([ simulation.attributes.except("id").merge(
            "billing_execution_authorization_id" => fresh_authorization.id, "billing_email_delivery_id" => second.id) ])
        end
        assert_foreign_key "fk_billing_execution_evidence_decision" do
          BillingExecutionEvidence.insert_all!([ reconciliation_link.attributes.except("id").merge(
            "billing_execution_authorization_id" => fresh_authorization.id, "billing_email_delivery_id" => second.id) ])
        end
        assert_foreign_key "fk_billing_execution_eligibility_incident" do
          BillingExecutionEligibilityEvidence.insert_all!([ eligibility_link.attributes.except("id").merge(
            "billing_execution_authorization_id" => fresh_authorization.id, "billing_email_delivery_id" => second.id) ])
        end
        assert BillingLocalSimulation.create!(shop_id: request.shop_id, billing_document_id: request.billing_document_id,
          billing_email_delivery_id: first.id, billing_execution_authorization_id: fresh_authorization.id)
        raise ActiveRecord::Rollback
      end
    end
  end

  private
    def assert_foreign_key(name)
      error = assert_raises(ActiveRecord::InvalidForeignKey) do
        BillingEmailDelivery.transaction(requires_new: true) { yield }
      end
      assert_equal name, error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
    end
end
