require "test_helper"
require "timeout"

class ShopStaffConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @owner = User.create!(email_address: "race-owner@example.com", password: "password-long-enough", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme concurrente")
    @manager = User.create!(email_address: "race-manager@example.com", password: "password-long-enough", email_verified_at: Time.current)
    @staff = User.create!(email_address: "race-staff@example.com", password: "password-long-enough", email_verified_at: Time.current)
    ActionMailer::Base.deliveries.clear
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      [ ShopStaffEvent, ShopStaffPermission, ShopStaffInvitation, ShopStaffMembership ].each { _1.where(shop_id: @shop.id).delete_all }
    end
    users = [ @owner, @manager, @staff ]
    Session.where(user_id: users.map(&:id)).delete_all
    @shop.delete
    @shop.seller_application.delete
    users.each(&:delete)
  end

  test "acceptance and invitation revocation never both succeed" do
    5.times do |round|
      invitation, token = invite(@owner, "race-#{round}@example.com", %w[catalog])
      recipient = User.create!(email_address: "race-#{round}@example.com", password: "password-long-enough", email_verified_at: Time.current)
      results = race(
        -> { ShopStaffWorkflow.accept!(actor: recipient, token:) && :accepted },
        -> { ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke_invitation!(invitation.id) && :revoked },
        users: [ recipient, @owner ]
      )

      assert_equal 1, results.count { _1.in?(%i[accepted revoked]) }, results.inspect
      ActsAsTenant.with_tenant(@shop) do
        invitation.reload
        assert_not(invitation.accepted_at && invitation.revoked_at)
        assert_equal (results.include?(:accepted) ? 1 : 0), ShopStaffMembership.active.where(user: recipient).count
      end
    ensure
      ActsAsTenant.without_tenant do
        ShopStaffEvent.where(subject_user: recipient).delete_all
        membership = ShopStaffMembership.find_by(user: recipient)
        ShopStaffPermission.where(shop_staff_membership: membership).delete_all if membership
        membership&.delete
      end
      Session.where(user: recipient).delete_all if recipient
      recipient&.delete
    end
  end

  test "an acceptance racing the revocation of its issuer never grants rights" do
    manager = add_member(@manager, %w[staff catalog])
    _, token = invite(@manager, @staff.email_address, %w[catalog])

    results = race(
      -> { ShopStaffWorkflow.accept!(actor: @staff, token:) && :accepted },
      -> { ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(manager.id) && :revoked },
      users: [ @staff, @owner ]
    )

    assert_includes results, :revoked
    access = ShopAccess.for(user: @staff, shop: @shop)
    # Either the acceptance ran first (then the owner still sees a member to revoke) or it was refused.
    if results.include?(:accepted)
      assert_equal %w[catalog], access.permissions
    else
      assert_nil access
    end
    assert_nil ShopAccess.for(user: @manager, shop: @shop)
  end

  private
    def invite(actor, email, permissions)
      Current.session = actor.sessions.create!
      invitation = ShopStaffWorkflow.new(actor:, shop: @shop).invite!(email:, permissions:)
      [ invitation, ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1] ]
    ensure
      Current.reset
    end

    def add_member(user, permissions)
      _, token = invite(@owner, user.email_address, permissions)
      Current.session = user.sessions.create!
      ShopStaffWorkflow.accept!(actor: user, token:)
    ensure
      Current.reset
    end

    def race(*actions, users:)
      sessions = users.map { _1.sessions.create! }
      ready, start = Queue.new, Queue.new
      threads = actions.each_with_index.map do |action, index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(sessions[index].id)
            ready << true
            Timeout.timeout(10) { start.pop }
            action.call
          rescue ShopStaffWorkflow::InvalidAction, Pundit::NotAuthorizedError => error
            error.class.name
          ensure
            Current.reset
          end
        end
      end
      actions.size.times { Timeout.timeout(10) { ready.pop } }
      actions.size.times { start << true }
      threads.map { |thread| Timeout.timeout(30) { thread.value } }
    ensure
      threads&.each { |thread| thread.join(30) }
    end
end
