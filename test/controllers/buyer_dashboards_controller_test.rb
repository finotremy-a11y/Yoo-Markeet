require "test_helper"

class BuyerDashboardsControllerTest < ActionDispatch::IntegrationTest
  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "requires authentication" do
    get buyer_dashboard_path
    assert_redirected_to new_session_path
    get new_session_path
    assert_select "a[href=?]", buyer_dashboard_path, count: 0
  end

  test "active users see empty dashboard and named shortcuts without account identifiers" do
    user = users(:one)
    user.update!(email_verified_at: nil)
    sign_in_as(user)
    get buyer_dashboard_path

    assert_response :success
    assert_select "h1", I18n.t("buyer_dashboard.title")
    assert_select "nav a[href=?]", buyer_dashboard_path, text: I18n.t("buyer_dashboard.title")
    {
      orders: orders_path, carts: carts_path, favorites: catalog_favorites_path,
      groups: groups_path, conversations: conversations_path,
      notifications: personal_notifications_path, account: account_path
    }.each do |name, path|
      assert_select "section[aria-labelledby=buyer-shortcuts] a[href=?]", path, text: I18n.t("buyer_dashboard.#{name}"), count: 1
    end
    assert_select "section[aria-labelledby=buyer-ongoing-orders] p", text: "0"
    assert_select "section[aria-labelledby=buyer-orders]", text: /#{Regexp.escape(I18n.t("orders.empty"))}/
    assert_select "section[aria-labelledby=buyer-weekly]", text: /#{Regexp.escape(I18n.t("buyer_dashboard.weekly_empty"))}/
    assert_select "section[aria-labelledby=buyer-conversations]", text: /#{Regexp.escape(I18n.t("messaging.empty"))}/
    assert_select "section[aria-labelledby=buyer-unread-notifications] p", text: "0"
    assert_select "aside nav[aria-label=?] a[aria-current=page]", I18n.t("buyer_dashboard.profile_navigation"),
      text: I18n.t("buyer_dashboard.dashboard")
    assert_select "main form", count: 0
    assert_select "main table", count: 0
    assert_no_match user.email_address, response.body
    assert_no_match users(:two).email_address, response.body
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_select 'meta[name="turbo-cache-control"][content="no-cache"]'
  end

  test "conversation subjects and unread notifications respect personal access and revocation" do
    buyer = users(:one)
    author = users(:two)
    outsider = User.create!(email_address: "buyer-dashboard-outsider@example.test", password: "password",
      email_verified_at: Time.current)
    sign_in_as(buyer)
    visible = build_conversation("Sujet <visible>", author, buyer)
    read_thread = build_conversation("Échange lu", author, buyer)
    hidden_thread = build_conversation("Échange masqué", author, buyer)
    revoked = build_conversation("Échange révoqué", author, buyer)
    private_thread = build_conversation("Échange tiers", author, outsider)
    unread = build_message_notification(visible, author, buyer)
    read = build_message_notification(read_thread, author, buyer)
    read.mark_read!
    hidden = build_message_notification(hidden_thread, author, buyer)
    hidden.message_notification.message.update!(status: "hidden")
    revoked_notice = build_message_notification(revoked, author, buyer)
    revoked.conversation_participants.find_by!(user: buyer).update!(revoked_at: Time.current)
    build_message_notification(private_thread, author, outsider)

    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-unread-notifications] p", text: "1"
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(visible), count: 1
    assert_includes response.body, "Sujet &lt;visible&gt;"
    assert_not_includes response.body, "Échange révoqué"
    assert_not_includes response.body, "Échange tiers"
    assert_nil unread.reload.read_at
    assert_nil revoked_notice.reload.read_at

    unread.mark_read!
    get buyer_dashboard_path
    assert_select "section[aria-labelledby=buyer-unread-notifications] p", text: "0"
  end

  test "cart lines and active memberships count only the buyer across shops" do
    buyer = users(:one)
    other = users(:two)
    first_shop = build_shop("cart-first")
    second_shop = build_shop("cart-second")
    [ first_shop, second_shop ].each do |shop|
      ActsAsTenant.with_tenant(shop) do
        product = Product.create!(name: "Produit en quantité exacte", unit_code: "kg",
          minimum_quantity: "0.001", quantity_step: "0.001")
        cart = Cart.create!(user: buyer)
        cart.cart_items.create!(shop:, product:, quantity: "1.250")
        other_cart = Cart.create!(user: other)
        other_cart.cart_items.create!(shop:, product:, quantity: "9.000")
      end
    end
    _active_group, = build_group(first_shop, buyer, "Adhésion active")
    suspended_group, = build_group(second_shop, buyer, "Groupe suspendu")
    ActsAsTenant.with_tenant(second_shop) { suspended_group.update!(status: "suspended", suspended_at: Time.current) }
    _left_group, left_membership = build_group(first_shop, buyer, "Ancienne adhésion")
    invited_group, = build_group(second_shop, other, "Invitation seulement")
    ActsAsTenant.with_tenant(first_shop) { left_membership.update!(status: "left", left_at: Time.current) }
    ActsAsTenant.with_tenant(second_shop) do
      GroupInvitation.create!(group: invited_group, invited_by: second_shop.user, role: "member",
        recipient_email: buyer.email_address, token_digest: SecureRandom.hex(32), expires_at: 1.day.from_now)
    end
    sign_in_as(buyer)

    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-cart-lines] p", text: "2"
    assert_select "section[aria-labelledby=buyer-cart-lines]", text: /sans additionner les quantités/
    assert_select "section[aria-labelledby=buyer-joined-groups] p", text: "2"
    assert_select "section[aria-labelledby=buyer-joined-groups]", text: /hors invitations/
  end

  test "last accessible message uses the existing author and creation date without marking it read" do
    buyer = users(:one)
    author = users(:two)
    thread = build_conversation("Échange visible", author, buyer)
    thread.messages.create!(author: buyer, body: "Contenu plus ancien", idempotency_key: SecureRandom.uuid,
      status: "published", published_at: 4.hours.ago, created_at: 4.hours.ago)
    visible = thread.messages.create!(author:, body: "Contenu visible", idempotency_key: SecureRandom.uuid,
      status: "published", published_at: 2.hours.ago, created_at: 2.hours.ago)
    thread.messages.create!(author:, body: "Contenu masqué", idempotency_key: SecureRandom.uuid,
      status: "hidden", published_at: 1.hour.ago, created_at: 1.hour.ago)
    notice = MessageNotification.create!(message: visible, recipient: buyer)
    personal = PersonalNotification.find_by!(message_notification: notice)
    sign_in_as(buyer)

    get buyer_dashboard_path
    assert_response :success
    expected = I18n.t("buyer_dashboard.last_message", author: I18n.t("messaging.sender", number: author.id),
      time: I18n.l(visible.created_at.in_time_zone("Paris"), format: :short))
    assert_select "section[aria-labelledby=buyer-conversations] li", text: /#{Regexp.escape(expected)}/
    assert_not_includes response.body, "Contenu visible"
    assert_not_includes response.body, "Contenu masqué"
    assert_nil personal.reload.read_at

    author.update_columns(account_closed_at: Time.current)
    get buyer_dashboard_path
    assert_select "section[aria-labelledby=buyer-conversations] li", text: /#{Regexp.escape(I18n.t("accounts.closed_display_name"))}/
    assert_nil personal.reload.read_at

    pending = thread.messages.create!(author: buyer, body: "Message non envoyé", idempotency_key: SecureRandom.uuid,
      status: "awaiting_text_confirmation", created_at: 30.minutes.ago)
    get buyer_dashboard_path
    expected = I18n.t("buyer_dashboard.last_message", author: I18n.t("messaging.sender", number: buyer.id),
      time: I18n.l(pending.created_at.in_time_zone("Paris"), format: :short))
    assert_select "section[aria-labelledby=buyer-conversations] li", text: /#{Regexp.escape(expected)}.*non envoyé/
    assert_nil personal.reload.read_at
  end

  test "conversations are paginated without revealing another user's threads" do
    buyer = users(:one)
    author = users(:two)
    threads = 5.times.map { |index| build_conversation("Échange #{index}", author, buyer) }
    outsider = User.create!(email_address: "buyer-dashboard-pages@example.test", password: "password",
      email_verified_at: Time.current)
    foreign = build_conversation("Autre personne", author, outsider)
    sign_in_as(buyer)

    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-conversations] li", count: 4
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(foreign), count: 0
    assert_select "nav[aria-label=?]", I18n.t("buyer_dashboard.conversations_pages")
    get buyer_dashboard_path, params: { conversations_page: 2 }
    assert_response :success
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(threads.first), count: 1
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(foreign), count: 0
  end

  test "unread group notifications only count messages in the current membership period" do
    buyer = users(:one)
    shop = build_shop("message-group")
    group, membership = build_group(shop, buyer, "Groupe des échanges")
    ActsAsTenant.with_tenant(shop) { membership.update!(joined_at: 3.days.ago) }
    sign_in_as(buyer)
    NotificationPreferences.update!(actor: buyer, category: "group_announcements", channel: "app", enabled: true)
    conversation = Conversation.create!(scope_kind: "group", created_by: shop.user, shop:, group:, subject: "Discussion de groupe")
    message = conversation.messages.create!(author: shop.user, body: "Contenu synthétique", idempotency_key: "group-period",
      status: "published", published_at: 2.days.ago, shop_sender_first_name: "Camille")
    notice = MessageNotification.create!(message:, recipient: buyer)
    personal = PersonalNotification.find_by!(message_notification: notice)
    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-unread-notifications] p", text: "1"
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(conversation), count: 1
    sender = I18n.t("messaging.shop_sender", first_name: "Camille", shop: shop.name)
    assert_select "section[aria-labelledby=buyer-conversations] li", text: /#{Regexp.escape(sender)}/

    ActsAsTenant.with_tenant(shop) { membership.update!(joined_at: 1.day.ago) }
    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-unread-notifications] p", text: "0"
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(conversation), count: 1
    assert_select "section[aria-labelledby=buyer-conversations] li", text: /Dernier message accessible/, count: 0
    assert_nil personal.reload.read_at
  end

  test "staff shop conversations disappear when messaging permission is revoked" do
    shop = build_shop("staff")
    staff = users(:one)
    membership = ActsAsTenant.with_tenant(shop) do
      ShopStaffMembership.create!(user: staff, accepted_at: Time.current).tap do |record|
        record.permissions.create!(permission: "messaging", granted_by: shop.user, granted_at: Time.current)
      end
    end
    conversation = Conversation.create!(scope_kind: "shop", shop:, created_by: shop.user, subject: "Échange boutique")
    sign_in_as(staff)
    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(conversation), count: 1

    ActsAsTenant.with_tenant(shop) { membership.permissions.find_by!(permission: "messaging").destroy! }
    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(conversation), count: 0
    assert_not_includes response.body, conversation.subject
  end

  test "administrator conversations require a current reason and are audited" do
    admin = users(:one)
    admin.update_columns(platform_admin: true)
    conversation = build_conversation("Sujet administrateur", users(:two), users(:two))
    conversation.messages.create!(author: users(:two), body: "Contenu sous motif",
      idempotency_key: SecureRandom.uuid, status: "published", published_at: Time.current)
    sign_in_as(admin)
    Current.session.update!(mfa_verified_at: Time.current)

    assert_no_difference "PlatformAdminAccessLog.count" do
      get buyer_dashboard_path
      assert_response :success
      assert_not_includes response.body, conversation.subject
      assert_not_includes response.body, "Dernier message accessible"
      assert_includes response.body, I18n.t("messaging.reason_required")
    end
    post access_conversations_path, params: { access_reason: "Consultation synthétique" }
    assert_redirected_to conversations_path
    assert_difference "PlatformAdminAccessLog.count", 1 do
      get buyer_dashboard_path
      assert_response :success
      assert_select "section[aria-labelledby=buyer-conversations] a[href=?]", conversation_path(conversation), count: 1
      assert_select "section[aria-labelledby=buyer-conversations] li", text: /Dernier message accessible/
    end
    assert PlatformAdminAccessLog.exists?(actor: admin, subject_type: "Conversation", subject_id: conversation.id.to_s,
      reason: "Consultation synthétique")
    Current.session.reload.increment!(:admin_moderation_generation)
    get buyer_dashboard_path
    assert_response :success
    assert_not_includes response.body, conversation.subject
    assert_not_includes response.body, "Dernier message accessible"
  end

  test "orders are limited to the buyer across shops and ongoing excludes terminal statuses" do
    buyer = users(:one)
    other = users(:two)
    buyer.update!(seller: true)
    application = SellerApplication.create!(user: buyer, status: "accepted")
    own_shop = Shop.create!(user: buyer, seller_application: application, name: "Ferme personnelle")
    first_shop = build_shop("first")
    second_shop = build_shop("second")
    own = [
      build_order(own_shop, buyer, status: "submitted", created_at: 5.hours.ago),
      build_order(second_shop, buyer, status: "accepted", created_at: 4.hours.ago),
      build_order(first_shop, buyer, status: "refused", created_at: 3.hours.ago),
      build_order(second_shop, buyer, status: "cancelled", created_at: 2.hours.ago),
      build_order(first_shop, buyer, status: "delivered", created_at: 1.hour.ago)
    ]
    foreign = build_order(second_shop, other, status: "submitted", created_at: Time.current)
    sign_in_as(buyer)

    get buyer_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=buyer-ongoing-orders] p", text: "2"
    assert_select "section[aria-labelledby=buyer-orders] [role=region][tabindex='0'] table tbody tr", count: 4
    assert_select "section[aria-labelledby=buyer-orders] table th[scope=col]", count: 5
    assert_select "section[aria-labelledby=buyer-orders] table th[scope=row]", text: I18n.t("orders.number", number: own.last.id)
    own.drop(1).each { |order| assert_select "main a[href=?]", order_path(order), count: 1 }
    assert_select "main a[href=?]", order_path(own.first), count: 0
    assert_select "main a[href=?]", order_path(foreign), count: 0
    assert_select "nav[aria-label=?]", I18n.t("buyer_dashboard.orders_pages")

    get buyer_dashboard_path, params: { orders_page: 2 }
    assert_response :success
    assert_select "main a[href=?]", order_path(own.first), count: 1
    assert_select "main a[href=?]", order_path(foreign), count: 0
  end

  test "weekly offers require active membership and exclude drafts and other groups" do
    buyer = users(:one)
    shop = build_shop("groups")
    other_shop = build_shop("other-groups")
    group, membership = build_group(shop, buyer, "Groupe membre")
    other_group, = build_group(other_shop, users(:two), "Groupe privé")
    suspended_group, = build_group(shop, buyer, "Groupe suspendu")
    offer = build_offer(shop, group, "Offre visible")
    closed_offer = build_offer(shop, group, "Offre clôturée", closed: true)
    draft = build_offer(shop, group, "Brouillon privé", published: false)
    private_offer = build_offer(other_shop, other_group, "Offre privée")
    suspended_offer = build_offer(shop, suspended_group, "Offre groupe suspendu")
    ActsAsTenant.with_tenant(shop) { suspended_group.update!(status: "suspended", suspended_at: Time.current) }
    sign_in_as(buyer)

    get buyer_dashboard_path
    assert_response :success
    assert_select "main a[href=?]", group_weekly_offer_path(group, offer), count: 1
    assert_select "main a[href=?]", group_weekly_offer_path(group, closed_offer), count: 1
    assert_select "main a[href=?]", group_weekly_offer_path(group, draft), count: 0
    assert_select "main a[href=?]", group_weekly_offer_path(other_group, private_offer), count: 0
    assert_select "main a[href=?]", group_weekly_offer_path(suspended_group, suspended_offer), count: 0
    assert_not_includes response.body, other_group.name

    ActsAsTenant.with_tenant(shop) { membership.update!(status: "left", left_at: Time.current) }
    get buyer_dashboard_path
    assert_response :success
    assert_select "main a[href=?]", group_weekly_offer_path(group, offer), count: 0

    sign_in_as(shop.user)
    get buyer_dashboard_path
    assert_response :success
    assert_select "main a[href=?]", group_weekly_offer_path(group, offer), count: 1
    assert_select "main a[href=?]", group_weekly_offer_path(group, draft), count: 0
  end

  test "suspended accounts cannot access or navigate to the dashboard" do
    user = users(:one)
    user.update_columns(moderation_suspended_at: Time.current)
    sign_in_as(user)
    Current.session.update!(restricted: true)

    get buyer_dashboard_path
    assert_response :forbidden
    assert_select "a[href=?]", buyer_dashboard_path, count: 0
    assert_not BuyerDashboardPolicy.new(user, :buyer_dashboard).show?
  end

  test "closed accounts cannot resume their session" do
    user = users(:one)
    sign_in_as(user)
    user.update_columns(account_closed_at: Time.current)

    get buyer_dashboard_path
    assert_redirected_to new_session_path
    assert_not BuyerDashboardPolicy.new(user, :buyer_dashboard).show?
  end

  private
    def build_conversation(subject, author, member)
      conversation = Conversation.create!(scope_kind: "direct", created_by: author, subject:)
      conversation.conversation_participants.create!(user: member, joined_at: Time.current)
      conversation
    end

    def build_message_notification(conversation, author, recipient)
      message = conversation.messages.create!(author:, body: "Contenu synthétique", idempotency_key: SecureRandom.uuid,
        status: "published", published_at: Time.current)
      notice = MessageNotification.create!(message:, recipient:)
      PersonalNotification.find_by!(message_notification: notice)
    end

    def build_shop(suffix)
      seller = User.create!(email_address: "buyer-dashboard-#{suffix}@example.test", password: "password",
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: seller, status: "accepted")
      Shop.create!(user: seller, seller_application: application, name: "Ferme #{suffix}")
    end

    def build_order(shop, buyer, status:, created_at:)
      ActsAsTenant.with_tenant(shop) do
        point = FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Lieu fictif")
        slot = point.fulfillment_slots.create!(shop:, starts_at: 2.days.from_now,
          ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
        Order.create!(user: buyer, fulfillment_slot: slot, status:, created_at:,
          submission_key: SecureRandom.uuid, summary_digest: "synthetic", summary: { "test" => "synthetic" },
          fulfillment_confirmation_required: false, subtotal_cents: 200, fee_cents: 0, total_cents: 200)
      end
    end

    def build_group(shop, member, name)
      ActsAsTenant.with_tenant(shop) do
        group = Group.create!(name:)
        group.group_memberships.create!(user: shop.user, role: "primary", joined_at: Time.current)
        membership = group.group_memberships.create!(user: member, role: "member", joined_at: Time.current)
        group.update!(status: "active")
        [ group, membership ]
      end
    end

    def build_offer(shop, group, title, published: true, closed: false)
      Current.session = shop.user.sessions.create!
      ActsAsTenant.with_tenant(shop) do
        product = Product.create!(name: "Produit fictif", published: true)
        offer = WeeklyOfferWorkflow.prepare!(actor: shop.user, shop:,
          attributes: { title:, body: "Contenu fictif", week_starts_on: Date.current, orders_close_at: 2.days.from_now },
          product_ids: [ product.id ], group_ids: [ group.id ])
        if published
          token = WeeklyOfferWorkflow.preview!(actor: shop.user, offer:).fetch(:token)
          WeeklyOfferWorkflow.publish!(actor: shop.user, offer:, token:)
          WeeklyOfferWorkflow.close!(actor: shop.user, offer:) if closed
        end
        offer
      end
    ensure
      Current.reset
    end
end
