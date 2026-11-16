require "test_helper"

class ProductModerationReviewWorkflowTest < ActiveSupport::TestCase
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @seller_session = @seller.sessions.create!
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Tomates", published: true)
      Current.session = @admin_session
      @product.moderate!(actor: @admin, measure: "suspended", category: "prohibited_or_risky",
        reason: "Risque identifié", corrections: "Préciser")
    end
    Current.session = @seller_session
  end

  teardown { Current.reset }

  test "submission is scoped, unique, motivated and leaves the product suspended" do
    travel_to Time.find_zone!("Europe/Paris").local(2026, 4, 30, 12) do
      ActsAsTenant.with_tenant(@shop) do
        assert_raises(ActiveRecord::RecordInvalid) { submit!("  ") }
        review = submit!
        assert_equal "received", review.status
        assert_equal Date.new(2026, 5, 4), review.acknowledgement_due_on
        assert_equal Date.new(2026, 5, 15), review.decision_due_on
        assert_equal [ "submitted" ], review.events.pluck(:event_type)
        assert_raises(ActiveRecord::ReadOnlyRecord) { review.events.first.update!(message: "Modification") }
        assert_equal "suspended", @product.reload.moderation_status
        assert_empty Product.visible_in_catalog
        assert_raises(ArgumentError) { submit! }
        assert_equal review, ProductModerationReviewWorkflow.find_for!(reference: review.reference, actor: @seller)
      end
    end
  end

  test "seller, admin MFA and tenant are all checked" do
    ActsAsTenant.with_tenant(@shop) do
      review = submit!
      Current.session = @admin_session
      assert_raises(Pundit::NotAuthorizedError) { ProductModerationReviewWorkflow.submit!(product: @product, actor: @admin, statement: "Motif") }
      @admin_session.update!(mfa_verified_at: nil)
      assert_raises(Pundit::NotAuthorizedError) { ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) }
      Current.session = @seller_session
      assert_raises(Pundit::NotAuthorizedError) { ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @seller) }
      @shop.update!(closed_at: Time.current)
      assert_raises(Pundit::NotAuthorizedError) { ProductModerationReviewWorkflow.find_for!(reference: review.reference, actor: @seller) }
    end
    ActsAsTenant.without_tenant do
      assert_raises(Pundit::NotAuthorizedError) { ProductModerationReviewWorkflow.submit!(product: @product, actor: @seller, statement: "Motif") }
    end
  end

  test "information pauses the decision clock, acknowledgement remains independent" do
    ActsAsTenant.with_tenant(@shop) do
      travel_to Time.find_zone!("Europe/Paris").local(2026, 4, 30, 10)
      review = submit!
      Current.session = @admin_session
      ProductModerationReviewWorkflow.request_information!(review: review, actor: @admin, message: "Compléter")
      assert_raises(IOError) { ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) { raise IOError } }
      assert_nil review.reload.acknowledged_at
      ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) { }
      assert_equal "waiting_for_information", review.status
      assert_not review.deadline_warning_due?(at: Time.find_zone!("Europe/Paris").local(2026, 5, 15, 12))
      assert_not review.decision_overdue?(at: Time.find_zone!("Europe/Paris").local(2026, 5, 20, 12))
      assert_raises(AASM::InvalidTransition) do
        ProductModerationReviewWorkflow.decide!(review: review, actor: @admin, outcome: "lift", reason: "Conforme")
      end
      travel_to Time.find_zone!("Europe/Paris").local(2026, 5, 4, 10)
      Current.session = @seller_session
      ProductModerationReviewWorkflow.provide_information!(review: review, actor: @seller, message: "Informations complétées")
      assert_equal Date.new(2026, 5, 18), review.decision_due_on
      assert_equal "in_review", review.status
      assert_nil review.information_requested_at
      assert_equal %w[submitted information_requested acknowledged information_provided], review.events.pluck(:event_type)
    end
  end

  test "extension is motivated before the deadline and logged for notification" do
    ActsAsTenant.with_tenant(@shop) do
      review = submit!
      Current.session = @admin_session
      assert_raises(ArgumentError) do
        ProductModerationReviewWorkflow.extend_deadline!(review: review, actor: @admin, new_deadline: review.decision_due_on + 1, reason: "") { }
      end
      next_deadline = FrenchBusinessDays.add(review.decision_due_on, 2)
      previous_deadline = review.decision_due_on
      assert_raises(IOError) do
        ProductModerationReviewWorkflow.extend_deadline!(review: review, actor: @admin, new_deadline: next_deadline, reason: "Incident SMTP") { raise IOError }
      end
      assert_equal previous_deadline, review.reload.decision_due_on
      assert_not review.events.exists?(event_type: "deadline_extended")
      ProductModerationReviewWorkflow.extend_deadline!(review: review, actor: @admin, new_deadline: next_deadline, reason: "Analyse complémentaire") { }
      event = review.events.find_by!(event_type: "deadline_extended")
      assert_equal "deadline_extended", event.event_type
      assert_equal next_deadline, event.deadline_on
      assert_equal "Analyse complémentaire", event.message
      assert review.events.exists?(event_type: "deadline_notification_delivered")
      travel_to Time.find_zone!("Europe/Paris").local(next_deadline.year, next_deadline.month, next_deadline.day, 12) + 1.day
      @admin_session.update!(created_at: Time.current, last_activity_at: Time.current)
      assert_raises(ArgumentError) do
        ProductModerationReviewWorkflow.extend_deadline!(review: review, actor: @admin, new_deadline: FrenchBusinessDays.add(next_deadline, 1), reason: "Tardif") { }
      end
    end
  end

  test "urgent reviews appear first without changing publication" do
    ActsAsTenant.with_tenant(@shop) do
      review = submit!
      Current.session = @admin_session
      product = Product.create!(name: "Poires", published: true)
      product.moderate!(actor: @admin, measure: "suspended", category: "legal_or_platform_rules",
        reason: "Risque", corrections: "Corriger")
      Current.session = @seller_session
      other = ProductModerationReviewWorkflow.submit!(product: product, actor: @seller, statement: "Corrigé")
      Current.session = @admin_session
      ProductModerationReviewWorkflow.prioritize!(review: other, actor: @admin, urgent: true, reason: "Risque immédiat")
      assert_equal [ other, review ], ProductModerationReviewWorkflow.queue(actor: @admin).to_a
      ProductModerationReviewWorkflow.prioritize!(review: review, actor: @admin, urgent: true, reason: "Risque immédiat")
      assert_equal review, ProductModerationReviewWorkflow.queue(actor: @admin).first
      assert_equal "suspended", @product.reload.moderation_status
      assert_equal "urgent", review.events.last.outcome
    end
  end

  test "a lifted suspension does not publish an unpublished product" do
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(published: false)
      review = submit!
      Current.session = @admin_session
      ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) { }
      ProductModerationReviewWorkflow.decide!(review: review, actor: @admin, outcome: "lift", reason: "Conforme")
      assert_equal "none", @product.reload.moderation_status
      assert_not @product.published?
    end
  end

  test "warning and overdue indicators follow Paris calendar days" do
    travel_to Time.find_zone!("Europe/Paris").local(2026, 4, 30, 12) do
      ActsAsTenant.with_tenant(@shop) do
        review = submit!
        assert_not review.acknowledgement_overdue?(at: Time.utc(2026, 5, 4, 21, 59))
        assert review.acknowledgement_overdue?(at: Time.utc(2026, 5, 4, 22, 0))
        assert review.deadline_warning_due?(at: Time.find_zone!("Europe/Paris").local(2026, 5, 12, 12))
        assert review.decision_overdue?(at: Time.find_zone!("Europe/Paris").local(2026, 5, 16, 0))
      end
    end
  end

  %w[maintain modify lift].each do |outcome|
    test "#{outcome} is motivated, historized and changes only the intended moderation state" do
      ActsAsTenant.with_tenant(@shop) do
        review = submit!
        Current.session = @admin_session
        assert_raises(ArgumentError) do
          ProductModerationReviewWorkflow.decide!(review: review, actor: @admin, outcome: outcome, reason: "Motif", corrections: "Correction")
        end
        ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) { }
        assert_raises(ArgumentError) do
          ProductModerationReviewWorkflow.decide!(review: review, actor: @admin, outcome: outcome, reason: "", corrections: "Correction")
        end
        ProductModerationReviewWorkflow.decide!(review: review, actor: @admin, outcome: outcome, reason: "Décision motivée", corrections: "Correction attendue")
        assert_equal "decided", review.status
        assert_equal({ "maintain" => "suspended", "modify" => "correction_requested", "lift" => "none" }[outcome], @product.reload.moderation_status)
        assert @product.published?
        event = review.events.find_by!(event_type: "decided")
        assert_equal outcome, event.outcome
        assert_equal "Décision motivée", event.message
        assert_equal "Correction attendue", review.events.find_by!(event_type: "decision_corrections").message unless outcome == "lift"
        assert_raises(ArgumentError) { ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) }
      end
    end
  end

  test "a newer suspension invalidates a pending decision" do
    ActsAsTenant.with_tenant(@shop) do
      review = submit!
      Current.session = @admin_session
      ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) { }
      @product.moderate!(actor: @admin, measure: "suspended", category: "legal_or_platform_rules",
        reason: "Autre motif", corrections: "Autre correction")
      assert_raises(ArgumentError) do
        ProductModerationReviewWorkflow.decide!(review: review, actor: @admin, outcome: "lift", reason: "Conforme")
      end
      assert_equal "suspended", @product.reload.moderation_status
      assert_equal "in_review", review.reload.status
      ProductModerationReviewWorkflow.supersede!(review: review, actor: @admin, reason: "Nouvelle suspension")
      assert_equal "superseded", review.status
      Current.session = @seller_session
      assert_not_equal review.reference, submit!.reference
    end
  end

  test "a different tenant cannot access a review, and an unsuspended product cannot be submitted" do
    ActsAsTenant.with_tenant(@shop) do
      review = submit!
      other = users(:two)
      Current.session = @seller_session
      assert_raises(Pundit::NotAuthorizedError) { ProductModerationReviewWorkflow.find_for!(reference: review.reference, actor: other) }
      product = Product.create!(name: "Poires")
      assert_raises(ArgumentError) { ProductModerationReviewWorkflow.submit!(product: product, actor: @seller, statement: "Motif") }
      another_shop = Shop.new(id: @shop.id + 10_000)
      ActsAsTenant.with_tenant(another_shop) do
        assert_raises(ActiveRecord::RecordNotFound) { ProductModerationReviewWorkflow.find_for!(reference: review.reference, actor: @seller) }
        assert_raises(Pundit::NotAuthorizedError) { ProductModerationReviewWorkflow.acknowledge!(review: review, actor: @admin) }
      end
    end
  end

  private
    def submit!(statement = "Fiche corrigée")
      ProductModerationReviewWorkflow.submit!(product: @product, actor: @seller, statement: statement)
    end
end
