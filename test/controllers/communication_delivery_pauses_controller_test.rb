require "test_helper"

class CommunicationDeliveryPausesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = user("http-pause-owner")
    @owner.update!(seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "HTTP pause")
    @author = user("http-pause-author")
    @member = user("http-pause-member")
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(shop: @shop, user: @author, accepted_at: Time.current)
      @membership.permissions.create!(shop: @shop, permission: "communications", granted_by: @owner, granted_at: Time.current)
      communication = Communication.create!(scope_kind: "shop", shop: @shop, author: @author,
        category: "shop_news", target_kind: "shop_followers", subject: "Pause visible", body: "Body",
        idempotency_key: SecureRandom.uuid)
      communication.update!(status: "confirmed", confirmed_at: Time.current, confirmed_revision: communication.revision,
        confirmed_recipients_digest: "a" * 64)
      communication.communication_recipients.create!(shop_id: @shop.id, user: @member, channel: "app",
        confirmed_revision: communication.revision)
      @communication = communication
    end
    sign_in_as(@owner)
    @owner_session = Current.session
    ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(@membership.id, [])
    @pause = ActsAsTenant.with_tenant(@shop) { CommunicationDeliveryPause.open.find_by!(communication: @communication) }
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "owner sees the pause and explicitly resumes only after rights are restored" do
    get seller_communication_delivery_pauses_path
    assert_response :success
    assert_includes response.body, "Pause visible"
    assert_includes response.body, "Droit de communication retiré"
    patch seller_communication_delivery_pause_path(@pause)
    assert_redirected_to seller_communication_delivery_pauses_path
    assert_nil @pause.reload.resumed_at

    Current.session = @owner_session
    ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(@membership.id, %w[communications])
    patch seller_communication_delivery_pause_path(@pause)
    assert_redirected_to seller_communication_delivery_pauses_path
    assert_equal @owner.id, @pause.reload.resumed_by_id
  end

  test "a collaborator cannot view or resume owner pauses" do
    sign_in_as(@author)
    get seller_communication_delivery_pauses_path
    assert_response :not_found
    patch seller_communication_delivery_pause_path(@pause)
    assert_response :not_found
    assert_nil @pause.reload.resumed_at
  end

  test "another shop owner cannot see or resume the pause" do
    other_owner = user("http-pause-other-owner")
    other_owner.update!(seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    Shop.create!(user: other_owner, seller_application: application, name: "Other")
    sign_in_as(other_owner)
    get seller_communication_delivery_pauses_path
    assert_response :success
    assert_not_includes response.body, "Pause visible"
    patch seller_communication_delivery_pause_path(@pause)
    assert_response :not_found
    assert_nil @pause.reload.resumed_at
  end

  private
    def user(name)
      User.create!(email_address: "#{name}@example.com", password: "password", email_verified_at: Time.current)
    end
end
