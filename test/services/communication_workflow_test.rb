require "test_helper"

class CommunicationWorkflowTest < ActiveSupport::TestCase
  setup do
    @seller = create_user("communication-seller")
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme communication")
    @member = create_user("communication-member")
    @seller_session = @seller.sessions.create!
    @member_session = @member.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.current_tenant = @shop
    @group = Group.create!(shop: @shop, name: "Groupe communication")
    @group.group_memberships.create!(shop: @shop, user: @member, role: "primary",
      status: "active", joined_at: Time.current)
    @group.update!(status: "active")
    enable_preference(@member, "group_announcements", "app")
    enable_preference(@member, "group_announcements", "email")
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "an obsolete seller context cannot confirm a campaign or create messages" do
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 2)
    Current.set(shop_context_snapshot: [ @seller_session.id, @shop.id, 1 ]) do
      assert_no_difference [ "Message.count", "CommunicationRecipient.count" ] do
        assert_raises(ShopSelection::StaleContext) do
          CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
        end
      end
    end
    assert_equal "draft", communication.reload.status
  end

  test "confirmation binds the current session, revision, content, and exact recipient channels" do
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    recipients = communication.communication_recipients.order(:channel).to_a
    assert_equal %w[app email], recipients.map(&:channel)
    assert_equal [ @member.id, @member.id ], recipients.map(&:user_id)
    assert_equal [ @group.id ], recipients.first.communication_recipient_groups.pluck(:group_id)
    additional = create_user("communication-late")
    ActsAsTenant.with_tenant(@shop) do
      @group.group_memberships.create!(shop: @shop, user: additional, role: "member",
        status: "active", joined_at: Time.current)
    end
    enable_preference(additional, "group_announcements", "app")
    assert_no_difference "CommunicationRecipient.count" do
      CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    end
    Current.session = @seller.sessions.create!
    assert_raises(CommunicationWorkflow::StalePreview) do
      CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    end
  end

  test "general group publication remains readable with all alerts off and replay creates no duplicate" do
    enable_preference(@member, "group_announcements", "app", enabled: false)
    enable_preference(@member, "group_announcements", "email", enabled: false)
    default_member = create_user("communication-default-off")
    membership = @group.group_memberships.create!(shop: @shop, user: default_member, role: "member",
      status: "active", joined_at: Time.current)
    assert_not NotificationPreferences.enabled?(user: default_member, category: "group_announcements", channel: "app")
    assert_not NotificationPreferences.enabled?(user: default_member, category: "group_announcements", channel: "email")
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    assert_empty preview.fetch(:counts)
    assert_equal 2, preview.fetch(:candidate_count)
    assert_equal 1, preview.fetch(:publication_group_count)
    assert_equal 2, preview.fetch(:publication_member_count)

    assert_no_difference [ "CommunicationRecipient.count", "MessageNotification.count",
      "PersonalNotification.count", "ActionMailer::Base.deliveries.size" ] do
      assert_difference "Message.count", 1 do
        CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      end
      assert_no_difference "Message.count" do
        communication = CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      end
    end
    message = Conversation.find_by!(group_id: @group.id).messages.sole
    assert_equal communication.body, message.body
    assert_equal "published", message.status
    assert MessagePolicy.new(default_member, message).show?
    assert MessagePolicy::Scope.new(default_member, Message.all).resolve.exists?(message.id)
    assert_not message.update(body: "Contenu modifié")

    membership.update!(status: "left", left_at: Time.current, departure_reason: "left")
    assert_not MessagePolicy.new(default_member, message).show?
    membership.update!(status: "active", left_at: nil,
      joined_at: message.published_at + 1.second, departure_reason: nil)
    assert_not MessagePolicy.new(default_member, message).show?
    assert_not MessagePolicy::Scope.new(default_member, Message.all).resolve.exists?(message.id)
  end

  test "an opted out membership period change invalidates the publication preview" do
    enable_preference(@member, "group_announcements", "app", enabled: false)
    enable_preference(@member, "group_announcements", "email", enabled: false)
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    membership = @group.group_memberships.find_by!(user: @member)
    membership.update!(status: "left", left_at: Time.current, departure_reason: "left")
    membership.update!(status: "active", left_at: nil,
      joined_at: 1.second.from_now, departure_reason: nil)

    assert_no_difference [ "Message.count", "CommunicationRecipient.count" ] do
      assert_raises(CommunicationWorkflow::StalePreview) do
        CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      end
    end
    assert communication.reload.draft?
  end

  test "promotional group alerts do not automatically publish a conversation message" do
    enable_preference(@member, "promotions", "app")
    communication = CommunicationWorkflow.create!(actor: @seller, scope_kind: "shop", category: "promotions",
      target_kind: "groups", target_ids: [ @group.id ], subject: "Promotion facultative",
      body: "Contenu promotionnel", idempotency_key: SecureRandom.uuid)
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    assert_equal 0, preview.fetch(:publication_group_count)

    assert_no_difference "Message.count" do
      communication = CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    end
    assert_equal 1, communication.communication_recipients.count
    communication.communication_recipients.sole.update!(status: "sent", delivered_at: Time.current)
    assert CommunicationPolicy.new(@member, communication.reload).show?
    assert CommunicationPolicy::Scope.new(@member, Communication.all).resolve.exists?(communication.id)
  end

  test "a hidden canonical announcement cannot be reopened through its source or inbox" do
    communication, message, notification = delivered_group_announcement
    assert CommunicationPolicy.new(@member, communication).show?
    assert notification.readable_by?(@member)

    message.update!(status: "hidden")

    assert_not CommunicationPolicy.new(@member, communication).show?
    assert_not CommunicationPolicy::Scope.new(@member, Communication.all).resolve.exists?(communication.id)
    assert_not notification.readable_by?(@member)
    assert_not PersonalNotificationPolicy::Scope.new(@member, PersonalNotification.all).resolve.exists?(notification.id)
    assert CommunicationPolicy.new(@seller, communication).show?
    assert CommunicationPolicy::Scope.new(@seller, Communication.all).resolve.exists?(communication.id)
  end

  test "retention purge revokes general announcement source access without deleting the author archive" do
    communication, message, notification = delivered_group_announcement
    assert CommunicationPolicy.new(@member, communication).show?
    deadline = MessageRetention.deadline_for(message)
    assert_not_nil deadline

    travel_to(deadline + 1.second) { MessageRetention.call }

    assert_not Message.exists?(message.id)
    assert Communication.exists?(communication.id)
    assert_not CommunicationPolicy.new(@member, communication).show?
    assert_not CommunicationPolicy::Scope.new(@member, Communication.all).resolve.exists?(communication.id)
    assert_not notification.readable_by?(@member)
    assert_not PersonalNotificationPolicy::Scope.new(@member, PersonalNotification.all).resolve.exists?(notification.id)
    assert CommunicationPolicy.new(@seller, communication).show?
    assert CommunicationPolicy::Scope.new(@seller, Communication.all).resolve.exists?(communication.id)
  end

  test "database rejects confirmed communications without signed confirmation fields" do
    communication = create_draft
    invalid_confirmations = [
      { confirmed_revision: nil, confirmed_recipients_digest: nil },
      { confirmed_revision: communication.revision, confirmed_recipients_digest: nil }
    ]

    invalid_confirmations.each do |values|
      assert_raises(ActiveRecord::StatementInvalid) do
        Communication.transaction(requires_new: true) do
          Communication.where(id: communication.id).update_all(
            { status: "confirmed", confirmed_at: Time.current }.merge(values)
          )
        end
      end
    end
  end

  test "content or a newly eligible account invalidates the signed preview without creating recipients" do
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    CommunicationWorkflow.update!(actor: @seller, communication:, expected_revision: communication.revision,
      category: "group_announcements", target_kind: "groups", target_ids: [ @group.id ],
      subject: communication.subject, body: "Contenu modifié")
    assert_no_difference "CommunicationRecipient.count" do
      assert_raises(CommunicationWorkflow::StalePreview) do
        CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      end
    end

    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    additional = create_user("communication-additional")
    ActsAsTenant.with_tenant(@shop) do
      @group.group_memberships.create!(shop: @shop, user: additional, role: "member",
        status: "active", joined_at: Time.current)
    end
    enable_preference(additional, "group_announcements", "app")

    assert_no_difference "CommunicationRecipient.count" do
      assert_raises(CommunicationWorkflow::StalePreview) do
        CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      end
    end
  end

  test "a preference change after preview invalidates the signed consent snapshot" do
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    enable_preference(@member, "group_announcements", "app", enabled: false)
    enable_preference(@member, "group_announcements", "app", enabled: true)

    assert_no_difference "CommunicationRecipient.count" do
      assert_raises(CommunicationWorkflow::StalePreview) do
        CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      end
    end
  end

  test "preference withdrawal and group suspension suppress queued channels" do
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    app_delivery = communication.communication_recipients.find_by!(user: @member, channel: "app")
    enable_preference(@member, "group_announcements", "app", enabled: false)
    enable_preference(@member, "group_announcements", "app", enabled: true)
    CommunicationDeliveryJob.perform_now(app_delivery.id)
    assert_equal "suppressed", app_delivery.reload.status
    assert_equal "preference_withdrawn", app_delivery.suppression_reason

    email_delivery = communication.communication_recipients.find_by!(user: @member, channel: "email")
    @group.update_columns(status: "suspended", suspended_at: Time.current, suspension_reason: "test")
    CommunicationDeliveryJob.perform_now(email_delivery.id)
    assert_equal "suppressed", email_delivery.reload.status
    assert_equal "group_suspended", email_delivery.suppression_reason
  end

  test "leaving and rejoining before delivery does not restore the confirmed group period" do
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    delivery = communication.communication_recipients.find_by!(user: @member, channel: "app")
    membership = @group.group_memberships.find_by!(user: @member)
    membership.update!(status: "left", left_at: Time.current, departure_reason: "left")
    membership.update!(status: "active", left_at: nil, joined_at: 1.minute.from_now, departure_reason: nil)

    CommunicationDeliveryJob.perform_now(delivery.id)
    assert_equal "suppressed", delivery.reload.status
    assert_equal "membership_revoked", delivery.suppression_reason
  end

  test "recipient show and inbox scope deny old group communications after rejoining" do
    communication = create_draft
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    communication.reload
    recipient = communication.communication_recipients.find_by!(user: @member, channel: "app")
    recipient.update!(status: "sent", delivered_at: Time.current)
    notification = PersonalNotification.record!(user: @member, kind: "communication",
      source_key: "communication_recipient:#{recipient.id}")
    assert CommunicationPolicy.new(@member, communication).show?
    assert CommunicationPolicy::Scope.new(@member, Communication.all).resolve.exists?(communication.id)
    assert notification.readable_by?(@member)
    assert PersonalNotificationPolicy::Scope.new(@member, PersonalNotification.all).resolve.exists?(notification.id)

    @group.update_columns(status: "suspended", suspended_at: Time.current, suspension_reason: "test")
    assert_not CommunicationPolicy.new(@member, communication).show?
    assert_not CommunicationPolicy::Scope.new(@member, Communication.all).resolve.exists?(communication.id)
    assert_not notification.readable_by?(@member)
    assert_not PersonalNotificationPolicy::Scope.new(@member, PersonalNotification.all).resolve.exists?(notification.id)
    @group.update_columns(status: "active", suspended_at: nil, suspension_reason: nil)

    membership = @group.group_memberships.find_by!(user: @member)
    membership.update!(status: "left", left_at: Time.current, departure_reason: "left")
    membership.update!(status: "active", left_at: nil,
      joined_at: communication.confirmed_at + 1.second, departure_reason: nil)

    assert_not CommunicationPolicy.new(@member, communication).show?
    assert_not CommunicationPolicy::Scope.new(@member, Communication.all).resolve.exists?(communication.id)
    assert_not notification.readable_by?(@member)
    assert_not PersonalNotificationPolicy::Scope.new(@member, PersonalNotification.all).resolve.exists?(notification.id)
  end

  test "shop follower targeting never reveals recipients and is rechecked at confirmation" do
    ActsAsTenant.with_tenant(@shop) { ShopFollow.create!(shop: @shop, user: @member) }
    enable_preference(@member, "shop_news", "app")
    communication = CommunicationWorkflow.create!(actor: @seller, scope_kind: "shop", category: "shop_news",
      target_kind: "shop_followers", target_ids: [], subject: "Actualité", body: "Contenu public",
      idempotency_key: SecureRandom.uuid)
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    ActsAsTenant.with_tenant(@shop) { ShopFollow.where(shop: @shop, user: @member).delete_all }
    assert_raises(CommunicationWorkflow::StalePreview) do
      CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    end
    assert_empty communication.communication_recipients
  end

  test "platform profile filters resolve only active verified accounts in the selected profile" do
    admin = create_platform_admin
    seller_without_shop = create_user("communication-platform-seller")
    seller_without_shop.update!(seller: true)
    classic_user = create_user("communication-platform-classic")
    enable_preference(@seller, "shop_news", "app")
    enable_preference(classic_user, "shop_news", "app")

    seller_communication = create_platform_draft(admin, "platform_sellers")
    seller_preview = CommunicationWorkflow.preview!(actor: admin, communication: seller_communication)
    expected_seller_ids = User.where(seller: true, account_closed_at: nil, moderation_suspended_at: nil)
      .where.not(email_verified_at: nil).where.not(id: admin.id).pluck(:id).sort
    assert_equal expected_seller_ids.size, seller_preview.fetch(:candidate_count)
    CommunicationWorkflow.confirm!(actor: admin, communication: seller_communication, token: seller_preview.fetch(:token))
    assert_equal expected_seller_ids, seller_communication.reload.communication_targets.pluck(:user_id).sort

    customer_communication = create_platform_draft(admin, "platform_customers")
    customer_preview = CommunicationWorkflow.preview!(actor: admin, communication: customer_communication)
    expected_customer_ids = User.where(seller: false, platform_admin: false,
      account_closed_at: nil, moderation_suspended_at: nil)
      .where.not(email_verified_at: nil).where.not(id: admin.id).pluck(:id).sort
    assert_equal expected_customer_ids.size, customer_preview.fetch(:candidate_count)
    CommunicationWorkflow.confirm!(actor: admin, communication: customer_communication,
      token: customer_preview.fetch(:token))
    assert_equal expected_customer_ids, customer_communication.reload.communication_targets.pluck(:user_id).sort
  end

  test "platform shop-responsible filter includes open shops and excludes closed shops" do
    admin = create_platform_admin
    closed_owner = create_user("communication-platform-closed-owner")
    closed_owner.update!(seller: true)
    closed_application = SellerApplication.create!(user: closed_owner, status: "accepted")
    closed_shop = Shop.create!(user: closed_owner, seller_application: closed_application, name: "Closed shop")
    closed_shop.update!(closed_at: Time.current)
    enable_preference(@seller, "shop_news", "app")
    communication = create_platform_draft(admin, "platform_shop_responsibles")
    preview = CommunicationWorkflow.preview!(actor: admin, communication:)
    open_shop_owner_ids = Shop.where(closed_at: nil).where.not(user_id: nil).pluck(:user_id)
    expected_ids = User.where(id: open_shop_owner_ids, account_closed_at: nil, moderation_suspended_at: nil)
      .where.not(email_verified_at: nil).where.not(id: admin.id).pluck(:id).sort

    assert_equal expected_ids.size, preview.fetch(:candidate_count)
    CommunicationWorkflow.confirm!(actor: admin, communication:, token: preview.fetch(:token))
    assert_equal expected_ids, communication.reload.communication_targets.pluck(:user_id).sort
    assert_not_includes expected_ids, closed_owner.id
  end

  test "platform all-accounts confirmation freezes every active verified account" do
    admin = create_platform_admin
    enable_preference(@member, "shop_news", "app")
    communication = create_platform_draft(admin, "platform_all_users")
    preview = CommunicationWorkflow.preview!(actor: admin, communication:)
    expected_ids = User.where(account_closed_at: nil, moderation_suspended_at: nil)
      .where.not(email_verified_at: nil).where.not(id: admin.id).pluck(:id).sort

    assert_equal expected_ids.size, preview.fetch(:candidate_count)
    CommunicationWorkflow.confirm!(actor: admin, communication:, token: preview.fetch(:token))
    assert_equal expected_ids, communication.reload.communication_targets.pluck(:user_id).sort
  end

  test "platform shop filter snapshots current links and does not add recipients at delivery" do
    admin = create_platform_admin
    unrelated = create_user("communication-platform-unrelated")
    [ @seller, @member ].each { |user| enable_preference(user, "shop_news", "app") }
    communication = create_platform_draft(admin, "platform_shop_accounts", target_shop_id: @shop.id)
    preview = CommunicationWorkflow.preview!(actor: admin, communication:)
    assert_equal 2, preview.fetch(:candidate_count)
    assert_equal @shop.name, communication.target_shop.name

    CommunicationWorkflow.confirm!(actor: admin, communication:, token: preview.fetch(:token))
    assert_equal [ @member.id, @seller.id ].sort, communication.reload.communication_targets.pluck(:user_id).sort
    assert_equal [ @member.id, @seller.id ].sort, communication.communication_recipients.pluck(:user_id).uniq.sort
    assert_not_includes communication.communication_targets.pluck(:user_id), unrelated.id
    assert_equal [ true, [] ], CommunicationWorkflow.delivery_context(communication.communication_recipients.first)
  end

  test "platform all-accounts preview expires if the eligible account set changes" do
    admin = create_platform_admin
    enable_preference(@member, "shop_news", "app")
    communication = create_platform_draft(admin, "platform_all_users")
    preview = CommunicationWorkflow.preview!(actor: admin, communication:)
    create_user("communication-platform-added-after-preview")

    assert_no_difference "CommunicationRecipient.count" do
      assert_raises(CommunicationWorkflow::StalePreview) do
        CommunicationWorkflow.confirm!(actor: admin, communication:, token: preview.fetch(:token))
      end
    end
    assert communication.reload.draft?
    assert_empty communication.communication_targets
  end

  test "platform audience previews reject sets above the delivery cap without truncating them" do
    admin = create_platform_admin
    now = Time.current
    prefix = SecureRandom.hex(6)
    User.insert_all!((CommunicationWorkflow::MAX_PLATFORM_TARGETS + 1).times.map do |index|
      {
        email_address: "communication-cap-#{prefix}-#{index}@example.com",
        password_digest: "test-digest",
        email_verified_at: now,
        created_at: now,
        updated_at: now
      }
    end)
    communication = create_platform_draft(admin, "platform_all_users")

    assert_no_difference "CommunicationTarget.count" do
      assert_raises(CommunicationWorkflow::InvalidAction) do
        CommunicationWorkflow.preview!(actor: admin, communication:)
      end
    end
    assert communication.reload.draft?
    assert_empty communication.communication_targets
  end

  private
    def delivered_group_announcement
      communication = create_draft
      preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
      communication = CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      recipient = communication.communication_recipients.find_by!(user: @member, channel: "app")
      recipient.update!(status: "sent", delivered_at: Time.current)
      notification = PersonalNotification.record!(user: @member, kind: "communication",
        source_key: "communication_recipient:#{recipient.id}")
      message = Conversation.find_by!(group_id: @group.id).messages.sole
      [ communication.reload, message, notification ]
    end

    def create_user(prefix)
      User.create!(email_address: "#{prefix}-#{SecureRandom.hex(5)}@example.com",
        password: "password", email_verified_at: Time.current)
    end

    def enable_preference(user, category, channel, enabled: true)
      previous = Current.session
      Current.session = user.sessions.create!
      NotificationPreferences.update!(actor: user, category:, channel:, enabled:)
    ensure
      Current.session = previous
    end

    def create_draft
      CommunicationWorkflow.create!(actor: @seller, scope_kind: "shop", category: "group_announcements",
        target_kind: "groups", target_ids: [ @group.id ], subject: "Information du groupe",
        body: "Contenu d’annonce", idempotency_key: SecureRandom.uuid)
    end

    def create_platform_admin
      admin = create_user("communication-platform-admin")
      admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
      MfaRecoveryCode.generate_for!(user: admin)
      PlatformAdminPromotion.call(user: admin)
      Current.session = admin.sessions.create!(mfa_verified_at: Time.current)
      admin
    end

    def create_platform_draft(admin, target_kind, target_shop_id: nil)
      CommunicationWorkflow.create!(actor: admin, scope_kind: "platform", category: "shop_news",
        target_kind:, target_ids: [], target_shop_id:, subject: "Information plateforme",
        body: "Contenu explicite", idempotency_key: SecureRandom.uuid)
    end
end
