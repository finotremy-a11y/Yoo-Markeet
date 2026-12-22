require "test_helper"

class ShopStaffWorkflowTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper
  include ActiveJob::TestHelper

  setup do
    @owner = users(:one)
    @shop = create_shop(@owner, "Ferme")
    @manager = verified_user("manager@example.com")
    @staff = verified_user("staff@example.com")
    @other = verified_user("other@example.com")
    ActionMailer::Base.deliveries.clear
  end

  teardown do
    Current.reset
  end

  test "an obsolete seller context cannot create or send a staff invitation" do
    session = @owner.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 2)
    Current.set(session:, shop_context_snapshot: [ session.id, @shop.id, 1 ]) do
      ActsAsTenant.with_tenant(@shop) do
        assert_no_difference [ "ShopStaffInvitation.count", "ActionMailer::Base.deliveries.size" ] do
          assert_raises(ShopSelection::StaleContext) do
            workflow(@owner).invite!(email: @staff.email_address, permissions: %w[catalog])
          end
        end
      end
    end
  end

  test "invitation keeps only a digest and sends the token by e-mail without any job" do
    invitation, token = nil
    assert_no_enqueued_jobs do
      invitation, token = invite(@owner, "Staff@Example.com ", %w[catalog stock])
    end

    assert_equal "staff@example.com", invitation.recipient_email
    assert_equal ShopStaffInvitation.digest(token), invitation.token_digest
    assert_equal 168.hours, invitation.expires_at - invitation.created_at
    stored = ActsAsTenant.with_tenant(@shop) { [ invitation.reload.attributes, ShopStaffEvent.all.map(&:attributes) ] }
    assert_not_includes stored.to_s, token
    events = ActsAsTenant.with_tenant(@shop) { ShopStaffEvent.order(:id).pluck(:action, :permission, :invitation_reference) }
    assert_equal [ [ "invited", "catalog", invitation.invitation_reference ], [ "invited", "stock", invitation.invitation_reference ] ], events
  end

  test "the recipient accepts once and receives the invited permissions" do
    _, token = invite(@owner, @staff.email_address, %w[professional_customers invoice_drafts])
    membership = accept(@staff, token)

    ActsAsTenant.with_tenant(@shop) do
      assert_equal %w[invoice_drafts professional_customers], membership.permission_keys.sort
      assert_equal [ @owner.id ], membership.permissions.pluck(:granted_by_id).uniq
      assert_equal %w[accepted granted granted], ShopStaffEvent.where.not(action: "invited").order(:id).pluck(:action)
    end
    assert ShopAccess.for(user: @staff, shop: @shop).allows?(:invoice_drafts)
    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(@staff, token) }
    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(@staff, "unknown-token") }
  end

  test "another or an unverified account cannot accept" do
    _, token = invite(@owner, @staff.email_address, %w[catalog])
    assert_raises(Pundit::NotAuthorizedError) { accept(@other, token) }

    @staff.update_columns(email_verified_at: nil)
    assert_raises(Pundit::NotAuthorizedError) { accept(@staff, token) }
    assert_nil ShopAccess.for(user: @staff, shop: @shop)
  end

  test "staff invitation after purge is accepted once by the verified address" do
    invitation, token, replacement = invitation_after_account_purge
    membership = accept(replacement, token)

    ActsAsTenant.with_tenant(@shop) do
      assert_equal replacement.id, membership.user_id
      assert_equal %w[catalog], membership.permission_keys
      assert invitation.reload.accepted_at
      assert_raises(ShopStaffWorkflow::InvalidAction) { accept(replacement, token) }
      assert_equal 1, ShopStaffMembership.where(user: replacement).count
    end
  end

  test "staff invitation after purge refuses another address and an invalid token" do
    invitation, token, replacement = invitation_after_account_purge
    assert_raises(Pundit::NotAuthorizedError) { accept(@other, token) }
    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(replacement, "invalid-token") }

    ActsAsTenant.with_tenant(@shop) do
      assert invitation.reload.usable?
      assert_not ShopStaffMembership.exists?(user: [ replacement, @other ])
    end
  end

  test "staff invitation after purge expires at its deadline" do
    invitation, token, replacement = invitation_after_account_purge
    travel_to(invitation.expires_at, with_usec: true) do
      assert_raises(ShopStaffWorkflow::InvalidAction) { accept(replacement, token) }
    end

    ActsAsTenant.with_tenant(@shop) do
      assert_nil invitation.reload.accepted_at
      assert_not ShopStaffMembership.exists?(user: replacement)
    end
  end

  test "staff invitation after purge refuses a withdrawn delegated permission" do
    manager = add_member(@manager, %w[staff catalog])
    invitation, token, replacement = invitation_after_account_purge(issuer: @manager)
    as(@owner) { workflow(@owner).update_permissions!(manager.id, %w[staff]) }

    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(replacement, token) }
    ActsAsTenant.with_tenant(@shop) do
      assert_nil invitation.reload.accepted_at
      assert_not ShopStaffMembership.exists?(user: replacement)
    end
  end

  test "staff invitation after purge refuses a revoked issuer" do
    manager = add_member(@manager, %w[staff catalog])
    invitation, token, replacement = invitation_after_account_purge(issuer: @manager)
    as(@owner) { workflow(@owner).revoke!(manager.id) }

    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(replacement, token) }
    ActsAsTenant.with_tenant(@shop) do
      assert_nil invitation.reload.accepted_at
      assert_not ShopStaffMembership.exists?(user: replacement)
    end
  end

  test "staff invitation after purge remains isolated between shops" do
    other_owner = verified_user("other-owner@example.com")
    other_shop = create_shop(other_owner, "Autre ferme")
    other_invitation = other_token = nil
    invitation, token, replacement = invitation_after_account_purge do |email|
      other_invitation = as(other_owner) do
        ShopStaffWorkflow.new(actor: other_owner, shop: other_shop).invite!(email:, permissions: %w[stock])
      end
      other_token = ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1]
    end

    first_membership = accept(replacement, token)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal %w[catalog], first_membership.permission_keys
      assert invitation.reload.accepted_at
    end
    ActsAsTenant.with_tenant(other_shop) do
      assert other_invitation.reload.usable?
      assert_not ShopStaffMembership.exists?(user: replacement)
    end
    assert_nil ShopAccess.for(user: replacement, shop: other_shop)
    second_membership = accept(replacement, other_token)
    ActsAsTenant.with_tenant(other_shop) { assert_equal %w[stock], second_membership.permission_keys }
    ActsAsTenant.with_tenant(@shop) { assert_equal %w[catalog], first_membership.reload.permission_keys }
  end

  test "staff invitation after purge refuses a closed shop" do
    invitation, token, replacement = invitation_after_account_purge
    @shop.update_columns(closed_at: Time.current)

    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(replacement, token) }
    ActsAsTenant.with_tenant(@shop) do
      assert_nil invitation.reload.accepted_at
      assert_not ShopStaffMembership.exists?(user: replacement)
    end
  end

  test "an invitation is usable until seven days and refused at expiry" do
    travel_to Time.current.change(usec: 0)
    invitation, token = invite(@owner, @staff.email_address, %w[catalog])
    travel_to(invitation.expires_at - 1.second) { accept(@staff, token) }

    late, late_token = invite(@owner, @other.email_address, %w[catalog])
    travel_to(late.expires_at) do
      assert_raises(ShopStaffWorkflow::InvalidAction) { accept(@other, late_token) }
    end
  end

  test "a revoked invitation cannot be accepted" do
    invitation, token = invite(@owner, @staff.email_address, %w[catalog])
    as(@owner) { workflow(@owner).revoke_invitation!(invitation.id) }

    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(@staff, token) }
    assert_raises(ShopStaffWorkflow::InvalidAction) { as(@owner) { workflow(@owner).revoke_invitation!(invitation.id) } }
  end

  test "an invitation dies when its issuer loses the right to delegate it" do
    manager = add_member(@manager, %w[staff catalog stock])
    _, catalog_token = invite(@manager, @staff.email_address, %w[catalog])
    _, stock_token = invite(@manager, @other.email_address, %w[stock])

    as(@owner) { workflow(@owner).update_permissions!(manager.id, %w[staff stock]) }
    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(@staff, catalog_token) }

    as(@owner) { workflow(@owner).revoke!(manager.id) }
    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(@other, stock_token) }
    assert_nil ShopAccess.for(user: @other, shop: @shop)
  end

  test "invitations are refused for the owner, active members, duplicates and closed shops" do
    add_member(@staff, %w[catalog])
    assert_raises(ShopStaffWorkflow::InvalidAction) { invite(@owner, @owner.email_address, []) }
    assert_raises(ShopStaffWorkflow::InvalidAction) { invite(@owner, @staff.email_address, []) }
    _, token = invite(@owner, @other.email_address, [])
    assert_raises(ShopStaffWorkflow::InvalidAction) { invite(@owner, @other.email_address, %w[catalog]) }
    assert_raises(ShopStaffWorkflow::InvalidAction) { invite(@owner, "outsider@example.com", %w[unknown]) }

    @shop.update_columns(closed_at: Time.current)
    assert_raises(ShopStaffWorkflow::InvalidAction) { accept(@other, token) }
  end

  test "a manager only delegates and changes rights inside his own scope" do
    add_member(@manager, %w[staff catalog])
    peer = add_member(verified_user("peer@example.com"), %w[staff])
    wider = add_member(verified_user("wider@example.com"), %w[catalog orders])
    inside = add_member(@staff, %w[catalog])
    owner_invitation, = invite(@owner, @other.email_address, %w[orders])

    assert_raises(Pundit::NotAuthorizedError) { invite(@manager, "x@example.com", %w[orders]) }
    assert_raises(Pundit::NotAuthorizedError) { invite(@manager, "x@example.com", %w[staff]) }
    as(@manager) do
      assert_raises(Pundit::NotAuthorizedError) { workflow(@manager).revoke!(peer.id) }
      assert_raises(Pundit::NotAuthorizedError) { workflow(@manager).revoke!(wider.id) }
      assert_raises(Pundit::NotAuthorizedError) { workflow(@manager).update_permissions!(wider.id, %w[catalog]) }
      assert_raises(Pundit::NotAuthorizedError) { workflow(@manager).update_permissions!(inside.id, %w[catalog orders]) }
      assert_raises(Pundit::NotAuthorizedError) { workflow(@manager).revoke_invitation!(owner_invitation.id) }
      own = ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.find_by!(user: @manager) }
      assert_raises(Pundit::NotAuthorizedError) { workflow(@manager).update_permissions!(own.id, %w[staff catalog]) }

      workflow(@manager).update_permissions!(inside.id, [])
      workflow(@manager).revoke!(inside.id)
    end
    assert_nil ShopAccess.for(user: @staff, shop: @shop)
    as(@owner) { workflow(@owner).revoke!(peer.id) }
  end

  test "revocation removes every right at once and a later invitation reuses the membership" do
    membership = add_member(@staff, %w[professional_customers invoice_drafts])
    as(@owner) { workflow(@owner).revoke!(membership.id) }

    assert_nil ShopAccess.for(user: @staff, shop: @shop)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 0, membership.permissions.count
      assert_equal [ "withdrawn", "invoice_drafts" ], ShopStaffEvent.where(action: "withdrawn").order(:id).first.attributes.values_at("action", "permission")
      assert_equal @owner, membership.reload.revoked_by
    end

    _, token = invite(@owner, @staff.email_address, %w[catalog])
    assert_equal membership.id, accept(@staff, token).id
    ActsAsTenant.with_tenant(@shop) { assert_equal %w[catalog], membership.reload.permission_keys }
  end

  test "rights of one shop never apply to another shop" do
    add_member(@manager, %w[staff catalog])
    other_shop = create_shop(users(:two), "Autre ferme")
    foreign = ActsAsTenant.with_tenant(other_shop) do
      ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
    end

    as(@manager) do
      assert_raises(Pundit::NotAuthorizedError) do
        ShopStaffWorkflow.new(actor: @manager, shop: other_shop).invite!(email: "x@example.com", permissions: [])
      end
      assert_raises(ActiveRecord::RecordNotFound) { workflow(@manager).revoke!(foreign.id) }
    end
    as(@owner) { assert_raises(ActiveRecord::RecordNotFound) { workflow(@owner).revoke!(foreign.id) } }
  end

  test "the acting session must belong to the actor" do
    Current.session = @other.sessions.create!
    assert_raises(Pundit::NotAuthorizedError) { workflow(@owner).invite!(email: "x@example.com", permissions: []) }
  end

  test "a failed delivery revokes the invitation" do
    original = ShopStaffMailer.method(:invitation)
    failure = Object.new
    failure.define_singleton_method(:deliver_now) { raise IOError, "refused" }
    ShopStaffMailer.define_singleton_method(:invitation) { |*| failure }
    as(@owner) do
      assert_raises(IOError) { workflow(@owner).invite!(email: @staff.email_address, permissions: []) }
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_not ShopStaffInvitation.sole.pending?
      assert_equal %w[invited invitation_revoked], ShopStaffEvent.order(:id).pluck(:action)
    end
  ensure
    ShopStaffMailer.singleton_class.remove_method(:invitation) if original
  end

  test "closing an account revokes its collaborator memberships" do
    membership = add_member(@staff, %w[catalog])
    @staff.update!(password: "password", password_confirmation: "password")

    assert_equal :closed, AccountClosure.call(user: @staff, password: "password")
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "revoked", membership.reload.status
      assert_equal [ [ "withdrawn", @staff.id ], [ "revoked", @staff.id ] ],
        ShopStaffEvent.order(:id).last(2).map { [ _1.action, _1.actor_id ] }
    end
  end

  private
    def invitation_after_account_purge(issuer: @owner)
      email = "staff-purge-#{SecureRandom.hex(6)}@example.test"
      assert_not User.exists?(email_address: email)
      invitation, token = invite(issuer, email, %w[catalog])
      yield email if block_given?
      original = User.create!(email_address: email, password: "password-long-enough",
        unverified_account_expires_at: 1.second.ago)
      assert_raises(Pundit::NotAuthorizedError) { accept(original, token) }

      PurgeUnverifiedAccountsJob.perform_now
      assert_not User.exists?(original.id)
      ActsAsTenant.with_tenant(@shop) { assert invitation.reload.usable? }
      replacement = User.create!(email_address: email, password: "password-long-enough")
      assert_raises(Pundit::NotAuthorizedError) { accept(replacement, token) }
      replacement.update!(email_verified_at: Time.current)
      [ invitation, token, replacement ]
    end

    def create_shop(user, name)
      application = SellerApplication.create!(user:, status: "accepted")
      user.update!(seller: true)
      Shop.create!(user:, seller_application: application, name:)
    end

    def verified_user(email)
      User.create!(email_address: email, password: "password-long-enough", email_verified_at: Time.current)
    end

    def as(user)
      previous = Current.session
      Current.session = user.sessions.create!
      yield
    ensure
      Current.session = previous
    end

    def workflow(actor)
      ShopStaffWorkflow.new(actor:, shop: @shop)
    end

    def invite(actor, email, permissions)
      invitation = as(actor) { workflow(actor).invite!(email:, permissions:) }
      token = ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1]
      [ invitation, token ]
    end

    def accept(user, token)
      as(user) { ShopStaffWorkflow.accept!(actor: user, token:) }
    end

    def add_member(user, permissions)
      _, token = invite(@owner, user.email_address, permissions)
      accept(user, token)
    end
end
