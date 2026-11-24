require "test_helper"

class WeeklyOfferWorkflowTest < ActiveSupport::TestCase
  setup do
    @seller = users(:one)
    @member = users(:two)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme offres")
    @session = @seller.sessions.create!
    Current.session = @session
    ActsAsTenant.current_tenant = @shop
    @group = active_group("Groupe A")
    @product = Product.create!(shop: @shop, name: "Pommes", published: true)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "publishing is atomic and idempotent and preserves published content" do
    offer = prepare
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer).fetch(:token)
    assert_difference "WeeklyOfferEvent.where(action: 'published').count", 1 do
      WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token)
      WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token)
    end
    assert_equal "published", offer.reload.status
    assert_not offer.update(title: "Contenu modifié")
    assert_not offer.weekly_offer_items.first.destroy
    assert_not offer.weekly_offer_targets.first.destroy
    assert_raises(WeeklyOfferWorkflow::InvalidAction) { prepare(offer: offer) }
    Current.session = @seller.sessions.create!
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token) }
    Current.session = @session
    WeeklyOfferWorkflow.close!(actor: @seller, offer: offer)
    assert_equal "closed", offer.reload.status
    assert_not offer.update(body: "Modification après clôture")
  end

  test "changed target revision, membership state of group, offer, or product invalidates preview" do
    offer = prepare
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer).fetch(:token)
    @group.update!(name: "Autre nom", revision: @group.revision + 1)
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token) }
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer).fetch(:token)
    @product.update!(name: "Poires")
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token) }
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer).fetch(:token)
    prepare(offer: offer)
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token) }
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer).fetch(:token)
    @group.update!(status: "suspended", suspended_at: Time.current)
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token) }
    assert_equal "draft", offer.reload.status
    assert_empty offer.weekly_offer_events.where(action: "published")
  end

  test "signed preview is bound to the persisted session and rejects tampering" do
    offer = prepare
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer).fetch(:token)
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: "#{token}x") }
    Current.session = @seller.sessions.create!
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token) }
    Current.session.destroy!
    assert_raises(Pundit::NotAuthorizedError) { WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token) }
    assert_equal "draft", offer.reload.status
  end

  test "an obsolete seller context cannot prepare an offer" do
    @session.update!(selected_shop_id: @shop.id, shop_context_version: 2)
    Current.set(shop_context_snapshot: [ @session.id, @shop.id, 1 ]) do
      assert_no_difference "WeeklyOffer.count" do
        assert_raises(ShopSelection::StaleContext) { prepare }
      end
    end
  end

  test "foreign products and groups are rejected without partial preparation" do
    other_seller = User.create!(email_address: "other-weekly@example.com", password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_seller, status: "accepted")
    other_shop = Shop.create!(user: other_seller, seller_application: application, name: "Autre ferme")
    other_product = other_group = nil
    ActsAsTenant.with_tenant(other_shop) do
      other_product = Product.create!(shop: other_shop, name: "Carottes", published: true)
      other_group = Group.create!(shop: other_shop, name: "Autre groupe")
    end
    assert_no_difference "WeeklyOffer.count" do
      assert_raises(WeeklyOfferWorkflow::InvalidAction) { prepare(product_ids: [ other_product.id ]) }
      assert_raises(WeeklyOfferWorkflow::InvalidAction) { prepare(group_ids: [ other_group.id ]) }
    end

    offer = prepare
    assert_raises(ActiveRecord::InvalidForeignKey) do
      WeeklyOfferItem.transaction(requires_new: true) do
        WeeklyOfferItem.insert_all!([ { shop_id: @shop.id, weekly_offer_id: offer.id, product_id: other_product.id } ])
      end
    end
    assert_raises(ActiveRecord::InvalidForeignKey) do
      WeeklyOfferTarget.transaction(requires_new: true) do
        WeeklyOfferTarget.insert_all!([ { shop_id: @shop.id, weekly_offer_id: offer.id, group_id: other_group.id } ])
      end
    end
    assert_raises(ActiveRecord::RecordNotUnique) do
      WeeklyOfferTarget.transaction(requires_new: true) do
        WeeklyOfferTarget.insert_all!([ { shop_id: @shop.id, weekly_offer_id: offer.id, group_id: @group.id } ])
      end
    end
  end

  test "no automatic promotional notifications and no limit on offers per week" do
    assert_no_difference [ "GroupNotification.count", "ActionMailer::Base.deliveries.size" ] do
      2.times do
        offer = prepare
        token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer).fetch(:token)
        WeeklyOfferWorkflow.publish!(actor: @seller, offer: offer, token: token)
      end
    end
    assert_equal 2, WeeklyOffer.where(status: "published").count
  end

  test "only active groups and available products can be confirmed" do
    offer = prepare
    @product.update!(available: false)
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer) }
    @product.update!(available: true)
    @group.update!(status: "suspended", suspended_at: Time.current)
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.preview!(actor: @seller, offer: offer) }
  end

  test "sharing a published offer creates one real group message without notifications" do
    offer = prepare
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer:).fetch(:token)
    WeeklyOfferWorkflow.publish!(actor: @seller, offer:, token:)
    share_preview = WeeklyOfferConversationShare.preview!(actor: @seller, offer:, group_ids: [ @group.id ])

    assert_no_difference [ "MessageNotification.count", "ActionMailer::Base.deliveries.size" ] do
      messages = WeeklyOfferConversationShare.share!(actor: @seller, offer:, token: share_preview.fetch(:token))
      assert_equal 1, messages.size
      assert_equal offer.id, messages.first.weekly_offer_id
      assert_equal "published", messages.first.status
      assert_equal @group.id, messages.first.conversation.group_id
      assert_equal messages.first.id, WeeklyOfferConversationShare.share!(actor: @seller, offer:,
        token: share_preview.fetch(:token)).first.id
    end
  end

  test "a published offer communication must use the promotions preference category" do
    offer = prepare
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer:).fetch(:token)
    WeeklyOfferWorkflow.publish!(actor: @seller, offer:, token:)

    assert_no_difference "Communication.count" do
      assert_raises(ActiveRecord::RecordInvalid) do
        Communication.create!(scope_kind: "shop", shop: @shop, author: @seller, weekly_offer: offer,
          category: "group_announcements", target_kind: "groups", subject: offer.title,
          body: offer.body, idempotency_key: SecureRandom.uuid)
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      Communication.transaction(requires_new: true) do
        Communication.insert_all!([ {
          scope_kind: "shop", shop_id: @shop.id, author_id: @seller.id, weekly_offer_id: offer.id,
          category: "group_announcements", target_kind: "groups", subject: offer.title, body: offer.body,
          status: "draft", revision: 1, idempotency_key: SecureRandom.uuid,
          created_at: Time.current, updated_at: Time.current
        } ])
      end
    end
  end

  test "stale draft update cannot overwrite a newer revision" do
    offer = prepare
    original_revision = offer.revision
    prepare(offer: offer)
    assert_raises(WeeklyOfferWorkflow::InvalidAction) do
      WeeklyOfferWorkflow.prepare!(actor: @seller, shop: @shop, offer: offer,
        expected_revision: original_revision, attributes: attributes.merge(title: "Écrasement"),
        product_ids: [ @product.id ], group_ids: [ @group.id ])
    end
    assert_equal "Panier de saison", offer.reload.title
  end

  test "staff publication preview is session-bound and withdrawn permission denies every operation" do
    staff = User.create!(email_address: "weekly-workflow-staff@example.com", password: "password", email_verified_at: Time.current)
    membership = ShopStaffMembership.create!(shop: @shop, user: staff, accepted_at: Time.current)
    membership.permissions.create!(shop: @shop, permission: "group_offers", granted_by: @seller, granted_at: Time.current)
    offer = prepare
    Current.session = staff.sessions.create!
    preview = WeeklyOfferWorkflow.preview!(actor: staff, offer:)
    Current.session = @session
    assert_raises(WeeklyOfferWorkflow::StalePreview) do
      WeeklyOfferWorkflow.publish!(actor: @seller, offer:, token: preview.fetch(:token))
    end
    Current.session = staff.sessions.create!
    assert_raises(WeeklyOfferWorkflow::StalePreview) { WeeklyOfferWorkflow.publish!(actor: staff, offer:, token: preview.fetch(:token)) }
    token = WeeklyOfferWorkflow.preview!(actor: staff, offer:).fetch(:token)
    membership.permissions.where(permission: "group_offers").delete_all
    assert_no_difference "WeeklyOfferEvent.count" do
      assert_raises(Pundit::NotAuthorizedError) { WeeklyOfferWorkflow.preview!(actor: staff, offer:) }
      assert_raises(Pundit::NotAuthorizedError) { WeeklyOfferWorkflow.publish!(actor: staff, offer:, token:) }
      assert_raises(Pundit::NotAuthorizedError) do
        WeeklyOfferWorkflow.prepare!(actor: staff, shop: @shop, offer:, expected_revision: offer.revision,
          attributes: attributes, product_ids: [ @product.id ], group_ids: [ @group.id ])
      end
      assert_raises(Pundit::NotAuthorizedError) { WeeklyOfferWorkflow.close!(actor: staff, offer:) }
    end
    assert_equal "draft", offer.reload.status
  end

  test "staff access is rejected if the resolved shop is different or ambiguous" do
    staff = User.create!(email_address: "weekly-resolved-staff@example.com", password: "password", email_verified_at: Time.current)
    membership = ShopStaffMembership.create!(shop: @shop, user: staff, accepted_at: Time.current)
    membership.permissions.create!(shop: @shop, permission: "group_offers", granted_by: @seller, granted_at: Time.current)
    offer = prepare
    Current.session = staff.sessions.create!
    other_owner = User.create!(email_address: "weekly-other-owner@example.com", password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre ferme")
    ActsAsTenant.with_tenant(other_shop) { ShopStaffMembership.create!(shop: other_shop, user: staff, accepted_at: Time.current) }
    assert_raises(Pundit::NotAuthorizedError) { WeeklyOfferWorkflow.preview!(actor: staff, offer:) }
    staff.update!(seller: true)
    application = SellerApplication.create!(user: staff, status: "accepted")
    Shop.create!(user: staff, seller_application: application, name: "Ferme personnelle")
    assert_raises(Pundit::NotAuthorizedError) { WeeklyOfferWorkflow.preview!(actor: staff, offer:) }
    assert_equal [ "prepared" ], offer.weekly_offer_events.pluck(:action)
  end

  private
    def active_group(name)
      group = Group.create!(shop: @shop, name: name)
      group.group_memberships.create!(shop: @shop, user: @member, role: "primary", status: "active", joined_at: Time.current)
      group.update!(status: "active")
      group
    end

    def attributes
      { title: "Panier de saison", body: "Fruits de saison", week_starts_on: Date.current,
        orders_close_at: 2.days.from_now }
    end

    def prepare(offer: nil, product_ids: [ @product.id ], group_ids: [ @group.id ])
      WeeklyOfferWorkflow.prepare!(actor: @seller, shop: @shop, offer: offer,
        expected_revision: offer&.reload&.revision, attributes: attributes, product_ids: product_ids, group_ids: group_ids)
    end
end
