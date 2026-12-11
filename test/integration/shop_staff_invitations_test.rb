require "test_helper"

class ShopStaffInvitationsTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @shop = create_shop(@owner, "Ferme")
    @manager = verified_user("manager@example.com")
    @staff = verified_user("staff@example.com")
    ActionMailer::Base.deliveries.clear
  end

  test "owner invites, recipient accepts once over HTTP and the token never reaches the logs" do
    log = capture_log do
      sign_in_as(@owner)
      get seller_staff_members_path
      assert_response :success
      post seller_staff_invitations_path, params: { shop_staff_invitation: { recipient_email: @staff.email_address, permissions: [ "", "catalog" ] } }
      assert_redirected_to seller_staff_members_path
      @token = ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1]
      sign_out

      sign_in_as(@staff)
      get show_shop_staff_invitation_path(token: @token)
      assert_response :success
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_equal "no-referrer", response.headers["Referrer-Policy"]
      post accept_shop_staff_invitation_path, params: { token: @token }
      assert_redirected_to root_path
      assert_equal I18n.t("shop_staff.invitation_accepted"), flash[:notice]
      post accept_shop_staff_invitation_path, params: { token: @token }
      assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    end

    assert @token.present?
    assert_includes log, "ShopStaffInvitationsController#accept"
    assert_includes log, "[FILTERED]"
    assert_not_includes log, @token
    assert_equal %w[catalog], ShopAccess.for(user: @staff, shop: @shop).permissions
  end

  test "an invitation page is refused to another account" do
    _, token = invite(@owner, @staff.email_address, %w[catalog])
    sign_in_as(@manager)
    get show_shop_staff_invitation_path(token:)
    assert_response :forbidden
    post accept_shop_staff_invitation_path, params: { token: }
    assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    assert_nil ShopAccess.for(user: @manager, shop: @shop)
  end

  test "a staff manager reaches only the staff pages and gets 403 outside his delegation" do
    manager = add_member(@manager, %w[staff catalog])
    wider = add_member(verified_user("wider@example.com"), %w[catalog orders])
    inside = add_member(@staff, %w[catalog])
    sign_in_as(@manager)

    get seller_staff_members_path
    assert_response :success
    get edit_seller_staff_member_path(inside)
    assert_response :success
    get seller_orders_path
    assert_response :not_found
    get seller_staff_events_path
    assert_response :not_found

    post seller_staff_invitations_path, params: { shop_staff_invitation: { recipient_email: "x@example.com", permissions: %w[orders] } }
    assert_response :forbidden
    get edit_seller_staff_member_path(wider)
    assert_response :forbidden
    delete seller_staff_member_path(wider)
    assert_response :forbidden
    get edit_seller_staff_member_path(manager)
    assert_response :forbidden
    patch seller_staff_member_path(inside), params: { shop_staff_membership: { permissions: %w[catalog orders] } }
    assert_response :forbidden
    patch seller_staff_member_path(inside), params: { shop_staff_membership: { permissions: %w[catalog unknown] } }
    assert_equal I18n.t("shop_staff.action_unavailable"), flash[:alert]

    delete seller_staff_member_path(inside)
    assert_redirected_to seller_staff_members_path
    assert_nil ShopAccess.for(user: @staff, shop: @shop)
    ActsAsTenant.with_tenant(@shop) { assert_equal "active", wider.reload.status }
  end

  test "a collaborator without the staff permission gets no staff page" do
    member = add_member(@staff, ShopStaffPermission::KEYS - %w[staff])
    sign_in_as(@staff)
    get seller_staff_members_path
    assert_response :not_found
    delete seller_staff_member_path(member)
    assert_response :not_found
    post seller_staff_invitations_path, params: { shop_staff_invitation: { recipient_email: "x@example.com", permissions: [] } }
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) { assert_equal 1, ShopStaffInvitation.count }
  end

  test "the next request after a revocation is refused" do
    manager = add_member(@manager, %w[staff])
    sign_in_as(@manager)
    get seller_staff_members_path
    assert_response :success
    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(manager.id) }
    get seller_staff_members_path
    assert_redirected_to shop_selection_path
    assert_nil Current.session.reload.selected_shop_id
  end

  test "records of another shop are not found" do
    other_owner = users(:two)
    other_shop = create_shop(other_owner, "Autre ferme")
    foreign_member = ActsAsTenant.with_tenant(other_shop) { ShopStaffMembership.create!(user: @staff, accepted_at: Time.current) }
    foreign_invitation, = with_session(other_owner) do
      [ ShopStaffWorkflow.new(actor: other_owner, shop: other_shop).invite!(email: "x@example.com", permissions: []) ]
    end

    sign_in_as(@owner)
    get edit_seller_staff_member_path(foreign_member)
    assert_response :not_found
    delete seller_staff_member_path(foreign_member)
    assert_response :not_found
    delete seller_staff_invitation_path(foreign_invitation)
    assert_response :not_found
    ActsAsTenant.with_tenant(other_shop) do
      assert_equal "active", foreign_member.reload.status
      assert foreign_invitation.reload.pending?
    end
  end

  test "withdrawing staff permission after editing blocks changes to members and invitations" do
    manager = add_member(@manager, %w[staff catalog])
    target = add_member(@staff, %w[catalog])
    invitation, = invite(@owner, "pending@example.com", %w[catalog])
    sign_in_as(@manager)
    get edit_seller_staff_member_path(target)
    assert_response :success
    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(manager.id, %w[catalog]) }
    before = ActsAsTenant.with_tenant(@shop) do
      [ target.reload.attributes, target.permission_keys, invitation.reload.attributes, ShopStaffEvent.count,
        ShopStaffInvitation.count, ActionMailer::Base.deliveries.size ]
    end
    patch seller_staff_member_path(target), params: { shop_staff_membership: { permissions: [] } }
    assert_response :not_found
    delete seller_staff_member_path(target)
    assert_response :not_found
    delete seller_staff_invitation_path(invitation)
    assert_response :not_found
    post seller_staff_invitations_path, params: { shop_staff_invitation: { recipient_email: "refused@example.com", permissions: %w[catalog] } }
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) do
      assert_equal before, [ target.reload.attributes, target.permission_keys, invitation.reload.attributes, ShopStaffEvent.count,
        ShopStaffInvitation.count, ActionMailer::Base.deliveries.size ]
    end
  end

  test "only the owner reads the rights history" do
    add_member(@staff, %w[catalog])
    sign_in_as(@owner)
    get seller_staff_events_path
    assert_response :success
    assert_includes response.body, I18n.t("shop_staff.events.accepted")
  end

  private
    def create_shop(user, name)
      application = SellerApplication.create!(user:, status: "accepted")
      user.update!(seller: true)
      Shop.create!(user:, seller_application: application, name:)
    end

    def verified_user(email)
      User.create!(email_address: email, password: "password-long-enough", email_verified_at: Time.current)
    end

    def with_session(user)
      previous = Current.session
      Current.session = user.sessions.create!
      yield
    ensure
      Current.session = previous
    end

    def invite(actor, email, permissions)
      invitation = with_session(actor) { ShopStaffWorkflow.new(actor:, shop: @shop).invite!(email:, permissions:) }
      [ invitation, ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1] ]
    end

    def add_member(user, permissions)
      _, token = invite(@owner, user.email_address, permissions)
      with_session(user) { ShopStaffWorkflow.accept!(actor: user, token:) }
    end

    def capture_log
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      logger.level = :debug
      Rails.logger.broadcast_to(logger)
      yield
      io.string
    ensure
      Rails.logger.stop_broadcasting_to(logger)
    end
end
