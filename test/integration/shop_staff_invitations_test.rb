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

  test "staff acceptance HTTP refuses an unverified recipient without changing rights" do
    recipient = User.create!(email_address: "unverified-staff@example.test", password: "password-long-enough")
    _, token = invite(@owner, recipient.email_address, %w[catalog])
    sign_in_as(recipient)
    before = staff_access_state

    post accept_shop_staff_invitation_path, params: { token: }

    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    assert_equal before, staff_access_state
    assert_nil ShopAccess.for(user: recipient, shop: @shop)
  end

  test "staff invitation HTTP survives purge and requires the recreated account to be verified before one acceptance" do
    email = "recreated-staff@example.test"
    assert_not User.exists?(email_address: email)
    invitation, token = invite(@owner, email, %w[catalog])
    original = User.create!(email_address: email, password: "password-long-enough",
      unverified_account_expires_at: 1.second.ago)
    original_id = original.id
    sign_in_as(original)
    before = staff_access_state

    post accept_shop_staff_invitation_path, params: { token: }
    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    assert_equal before, staff_access_state

    PurgeUnverifiedAccountsJob.perform_now
    assert_not User.exists?(original_id)
    assert_not Session.exists?(user_id: original_id)
    assert_equal before, staff_access_state
    ActsAsTenant.with_tenant(@shop) { assert invitation.reload.usable? }

    replacement = User.create!(email_address: email, password: "password-long-enough")
    assert_not_equal original_id, replacement.id
    sign_in_as(replacement)
    post accept_shop_staff_invitation_path, params: { token: }
    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    assert_equal before, staff_access_state
    assert_nil ShopAccess.for(user: replacement, shop: @shop)

    replacement.update!(email_verified_at: Time.current)
    get show_shop_staff_invitation_path(token:)
    assert_response :success
    post accept_shop_staff_invitation_path, params: { token: }
    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invitation_accepted"), flash[:notice]
    assert_equal %w[catalog], ShopAccess.for(user: replacement, shop: @shop).permissions
    ActsAsTenant.with_tenant(@shop) do
      assert invitation.reload.accepted_at
      assert_equal 1, ShopStaffMembership.where(user: replacement).count
    end
    assert_equal before.last, ActionMailer::Base.deliveries.size
    accepted = staff_access_state

    post accept_shop_staff_invitation_path, params: { token: }
    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    assert_equal accepted, staff_access_state
  end

  test "staff acceptance HTTP hides unknown links and does not change rights" do
    _, token = invite(@owner, @staff.email_address, %w[catalog])
    unknown_token = "unknown-#{SecureRandom.hex(16)}"
    sign_in_as(@manager)
    before = staff_access_state
    inaccessible_response = nil

    log = capture_log do
      post accept_shop_staff_invitation_path, params: { token: }
      assert_redirected_to root_path
      assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
      inaccessible_response = comparable_invitation_response
      assert_equal before, staff_access_state

      post accept_shop_staff_invitation_path, params: { token: unknown_token }
    end

    assert_equal before, staff_access_state
    assert_includes log, "ShopStaffInvitationsController#accept"
    assert_includes log, "[FILTERED]"
    assert_not_includes log, unknown_token
    assert_not_includes log, token
    assert_not_includes log, @staff.email_address
    assert_not_includes response.body, unknown_token
    assert_not_includes response.body, token
    assert_not_includes response.body, @staff.email_address
    assert_not_includes response.body, "AuthorizationNotPerformedError"
    assert_redirected_to root_path
    assert_equal inaccessible_response, comparable_invitation_response
    assert_nil ShopAccess.for(user: @manager, shop: @shop)
  end

  test "staff acceptance HTTP refuses revoked delegation and accepts another valid invitation once" do
    manager = add_member(@manager, %w[staff catalog])
    _, refused_token = invite(@manager, @staff.email_address, %w[catalog])
    recipient = verified_user("other-recipient@example.test")
    _, valid_token = invite(@owner, recipient.email_address, %w[stock])
    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(manager.id) }
    sign_in_as(@staff)
    before = staff_access_state

    post accept_shop_staff_invitation_path, params: { token: refused_token }
    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    assert_equal before, staff_access_state
    assert_nil ShopAccess.for(user: @staff, shop: @shop)

    sign_out
    sign_in_as(recipient)
    post accept_shop_staff_invitation_path, params: { token: valid_token }
    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invitation_accepted"), flash[:notice]
    assert_equal %w[stock], ShopAccess.for(user: recipient, shop: @shop).permissions
    accepted = staff_access_state

    post accept_shop_staff_invitation_path, params: { token: valid_token }
    assert_redirected_to root_path
    assert_equal I18n.t("shop_staff.invalid_invitation"), flash[:alert]
    assert_equal accepted, staff_access_state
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
    def comparable_invitation_response
      headers = response.headers.to_h.except("set-cookie", "x-request-id", "x-runtime")
      if headers["content-security-policy"]
        headers["content-security-policy"] = headers["content-security-policy"].gsub(/'nonce-[^']+'/, "'nonce-[per-request]'")
      end
      cookie = response.headers["set-cookie"]&.sub(/\A([^=]+)=[^;]*/, '\1=[per-request]')
      [ response.status, headers, cookie, response.body, flash[:alert] ]
    end

    def staff_access_state
      ActsAsTenant.with_tenant(@shop) do
        [ ShopStaffInvitation, ShopStaffMembership, ShopStaffPermission, ShopStaffEvent ]
          .map { |model| model.order(:id).map(&:attributes) } + [ ActionMailer::Base.deliveries.size ]
      end
    end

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
