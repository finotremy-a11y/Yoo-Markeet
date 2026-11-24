require "test_helper"
require "timeout"

class WeeklyOfferConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @owner = User.create!(email_address: "weekly-race-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @staff = User.create!(email_address: "weekly-race-staff@example.com", password: "password", email_verified_at: Time.current)
    @member = User.create!(email_address: "weekly-race-member@example.com", password: "password", email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme concurrence")
    @owner_session = @owner.sessions.create!
    @staff_session = @staff.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      @membership.permissions.create!(permission: "group_offers", granted_by: @owner, granted_at: Time.current)
      group = Group.create!(shop: @shop, name: "Groupe")
      group.group_memberships.create!(shop: @shop, user: @member, role: "primary", status: "active", joined_at: Time.current)
      group.update!(status: "active")
      product = Product.create!(shop: @shop, name: "Pomme", published: true)
      Current.session = @owner_session
      @offer = WeeklyOfferWorkflow.prepare!(actor: @owner, shop: @shop,
        attributes: { title: "Offre", body: "Contenu", week_starts_on: Date.current, orders_close_at: 2.days.from_now },
        product_ids: [ product.id ], group_ids: [ group.id ])
      Current.session = @staff_session
      @token = WeeklyOfferWorkflow.preview!(actor: @staff, offer: @offer).fetch(:token)
    end
    Current.reset
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      [ WeeklyOfferEvent, WeeklyOfferTarget, WeeklyOfferItem, WeeklyOffer, GroupMembership, Group,
        Product, ShopStaffEvent, ShopStaffPermission, ShopStaffMembership ].each { |model| model.where(shop_id: @shop.id).delete_all }
      @shop.delete
    end
    Session.where(user_id: [ @owner.id, @staff.id, @member.id ]).delete_all
    @application.delete
    [ @owner, @staff, @member ].each(&:delete)
  end

  test "publication waiting on the shop lock is denied after concurrent permission withdrawal" do
    worker = nil
    backend_pid = Queue.new
    ActsAsTenant.with_tenant(@shop) do
      ActiveRecord::Base.transaction do
        User.lock("FOR NO KEY UPDATE").find(@owner.id)
        @shop.lock!
        Current.session = @owner_session
        ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(@membership.id, [])
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            Current.session = Session.find(@staff_session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              backend_pid << connection.select_value("SELECT pg_backend_pid()")
              begin
                WeeklyOfferWorkflow.publish!(actor: User.find(@staff.id), offer: WeeklyOffer.find(@offer.id), token: @token)
                :published
              rescue Pundit::NotAuthorizedError
                :denied
              end
            end
          ensure
            Current.reset
          end
        end
        pid = Timeout.timeout(10) { backend_pid.pop }
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
        Timeout.timeout(10) do
          ActiveRecord::Base.uncached do
            sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive?
          end
        end
      end
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "draft", @offer.reload.status
      assert_equal [ "prepared" ], @offer.weekly_offer_events.order(:id).pluck(:action)
    end
  ensure
    worker&.join(30)
    Current.reset
  end
end
