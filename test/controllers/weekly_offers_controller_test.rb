require "test_helper"

class WeeklyOffersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    @member = users(:two)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme offres HTTP")
    ActsAsTenant.current_tenant = @shop
    @group = Group.create!(shop: @shop, name: "Groupe A")
    @membership = @group.group_memberships.create!(shop: @shop, user: @member, role: "primary", status: "active", joined_at: Time.current)
    @group.update!(status: "active")
    @product = Product.create!(shop: @shop, name: "Pomme", published: true)
    sign_in_as(@seller)
    @offer = WeeklyOfferWorkflow.prepare!(actor: @seller, shop: @shop,
      attributes: { title: "Offre privée", body: "Texte privé", week_starts_on: Date.current, orders_close_at: 2.days.from_now },
      product_ids: [ @product.id ], group_ids: [ @group.id ])
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "member cannot see draft but can consult a published offer and loses access on departure" do
    sign_in_as(@member)
    get group_weekly_offers_path(@group)
    assert_response :success
    assert_not_includes response.body, "Offre privée"
    get group_weekly_offer_path(@group, @offer)
    assert_response :not_found

    sign_in_as(@seller)
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: @offer).fetch(:token)
    WeeklyOfferWorkflow.publish!(actor: @seller, offer: @offer, token: token)
    @product.update!(name: "Pomme renommée")
    sign_in_as(@member)
    get group_weekly_offer_path(@group, @offer)
    assert_response :success
    assert_includes response.body, "Texte privé"
    assert_includes response.body, "Pomme"
    assert_not_includes response.body, "Pomme renommée"
    @membership.update!(status: "left", left_at: Time.current)
    get group_weekly_offers_path(@group)
    assert_response :not_found
    get group_weekly_offer_path(@group, @offer)
    assert_response :not_found
  end

  test "seller explicitly previews and confirms publication and replay is idempotent" do
    get seller_weekly_offer_path(@offer)
    assert_response :success
    get seller_weekly_offer_preview_path(@offer)
    assert_response :success
    assert_select "input[name=token]" do |elements|
      @token = elements.first["value"]
    end
    assert_difference "WeeklyOfferEvent.where(action: 'published').count", 1 do
      post seller_weekly_offer_publication_path(@offer), params: { token: @token }
      assert_redirected_to seller_weekly_offer_path(@offer)
      post seller_weekly_offer_publication_path(@offer), params: { token: @token }
      assert_redirected_to seller_weekly_offer_path(@offer)
    end
    assert_equal "published", @offer.reload.status
  end

  test "seller enters closing time in Paris time" do
    post seller_weekly_offers_path, params: { weekly_offer: {
      title: "Été", body: "Annonce", week_starts_on: "2030-07-01", orders_close_at: "2030-07-01T10:00",
      product_ids: @product.id.to_s, group_ids: @group.id.to_s
    } }
    assert_response :redirect
    assert_equal Time.utc(2030, 7, 1, 8), WeeklyOffer.find_by!(title: "Été").orders_close_at
  end

  test "checkbox arrays preserve committed selections on other pages and allow visible deselection" do
    products = 20.times.map { |i| Product.create!(shop: @shop, name: format("Abricot %02d", i), published: true) }
    groups = 20.times.map do |i|
      group = Group.create!(shop: @shop, name: format("Groupe Z %02d", i))
      group.group_memberships.create!(shop: @shop, user: @member, role: "primary", status: "active", joined_at: Time.current)
      group.update!(status: "active")
      group
    end
    WeeklyOfferWorkflow.prepare!(actor: @seller, shop: @shop, offer: @offer,
      expected_revision: @offer.revision, attributes: {}, product_ids: [ products.first.id ], group_ids: [ @group.id ])

    get edit_seller_weekly_offer_path(@offer), params: { products_page: 2, groups_page: 2 }
    assert_response :success
    assert_select "input[type=hidden][name='weekly_offer[product_ids][]'][value='#{products.first.id}']"
    assert_select "input[type=hidden][name='weekly_offer[group_ids][]'][value='#{@group.id}']"
    assert_select "label[for='weekly_offer_product_#{@product.id}']", text: @product.name
    assert_select "input[type=checkbox][value='#{@product.id}']:not([checked])"

    product_ids = css_select("input[type=hidden][name='weekly_offer[product_ids][]']").map { |input| input["value"] }
    group_ids = css_select("input[type=hidden][name='weekly_offer[group_ids][]']").map { |input| input["value"] }
    patch seller_weekly_offer_path(@offer), params: {
      revision: @offer.reload.revision, weekly_offer: {
        title: @offer.title, body: @offer.body, week_starts_on: @offer.week_starts_on,
        orders_close_at: "2030-07-01T10:00",
        product_ids: product_ids + [ @product.id.to_s ], group_ids: group_ids + [ groups.last.id.to_s ]
      }
    }
    assert_redirected_to seller_weekly_offer_path(@offer)
    assert_equal [ products.first.id, @product.id ].sort, @offer.weekly_offer_items.pluck(:product_id).sort
    assert_equal [ @group.id, groups.last.id ].sort, @offer.weekly_offer_targets.pluck(:group_id).sort

    get edit_seller_weekly_offer_path(@offer)
    assert_response :success
    assert_select "input[type=checkbox][id='weekly_offer_product_#{products.first.id}'][checked]"
    assert_select "input[type=hidden][name='weekly_offer[product_ids][]'][value='#{@product.id}']"
    product_ids = css_select("input[type=hidden][name='weekly_offer[product_ids][]']").map { |input| input["value"] }
    patch seller_weekly_offer_path(@offer), params: {
      revision: @offer.reload.revision, weekly_offer: {
        title: @offer.title, body: @offer.body, week_starts_on: @offer.week_starts_on,
        orders_close_at: "2030-07-01T10:00", product_ids: product_ids,
        group_ids: [ @group.id.to_s, groups.last.id.to_s ]
      }
    }
    assert_redirected_to seller_weekly_offer_path(@offer)
    assert_equal [ @product.id ], @offer.weekly_offer_items.pluck(:product_id)
  end

  test "ambiguous and nonexistent Paris closing times are rejected without saving" do
    [ "2030-03-31T02:30", "2030-10-27T02:30" ].each do |time|
      assert_no_difference "WeeklyOffer.count" do
        post seller_weekly_offers_path, params: { weekly_offer: {
          title: "Clôture invalide", body: "Annonce", week_starts_on: "2030-03-25",
          orders_close_at: time, product_ids: [ @product.id.to_s ], group_ids: [ @group.id.to_s ]
        } }
      end
      assert_response :unprocessable_entity
      assert_includes response.body, I18n.t("weekly_offers.invalid")
      assert_select "input[id='weekly_offer_product_#{@product.id}'][checked]"
      assert_select "input[id='weekly_offer_group_#{@group.id}'][checked]"
    end
  end

  test "member and another seller cannot access or publish seller draft" do
    sign_in_as(@member)
    get seller_weekly_offer_path(@offer)
    assert_response :not_found
    post seller_weekly_offer_publication_path(@offer), params: { token: "invalid" }
    assert_response :not_found
    other = User.create!(email_address: "other-seller-weekly@example.com", password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    Shop.create!(user: other, seller_application: application, name: "Autre ferme")
    sign_in_as(other)
    get seller_weekly_offer_path(@offer)
    assert_response :not_found
    post seller_weekly_offer_publication_path(@offer), params: { token: "invalid" }
    assert_response :not_found
    assert_equal "draft", @offer.reload.status
  end

  test "offer from another targeted group is not accessible by guessing its id" do
    second = Group.create!(shop: @shop, name: "Groupe B")
    another_member = User.create!(email_address: "other-weekly-member@example.com", password: "password", email_verified_at: Time.current)
    second.group_memberships.create!(shop: @shop, user: another_member, role: "primary", status: "active", joined_at: Time.current)
    second.update!(status: "active")
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: @offer).fetch(:token)
    WeeklyOfferWorkflow.publish!(actor: @seller, offer: @offer, token: token)
    sign_in_as(another_member)
    get group_weekly_offer_path(second, @offer)
    assert_response :not_found
    get group_weekly_offer_path(@group, @offer)
    assert_response :not_found
  end

  test "authorized staff manage offers while sharing stays owner-only and revocation takes effect" do
    staff = User.create!(email_address: "weekly-staff@example.com", password: "password", email_verified_at: Time.current)
    membership = ShopStaffMembership.create!(shop: @shop, user: staff, accepted_at: Time.current)
    membership.permissions.create!(shop: @shop, permission: "group_offers", granted_by: @seller, granted_at: Time.current)
    sign_in_as(staff)
    session_id = Current.session.id

    get seller_weekly_offers_path
    assert_response :success
    assert_includes response.body, @offer.title
    assert_select "a[href=?]", seller_weekly_offers_path, minimum: 1
    get new_seller_weekly_offer_path
    assert_response :success
    post seller_weekly_offers_path, params: { weekly_offer: {
      title: "Offre collaborateur", body: "Contenu", week_starts_on: Date.current,
      orders_close_at: "#{10.days.from_now.in_time_zone('Paris').to_date}T12:00",
      product_ids: [ @product.id ], group_ids: [ @group.id ]
    } }
    assert_response :redirect
    offer = WeeklyOffer.find_by!(title: "Offre collaborateur")
    assert_equal staff.id, offer.created_by_id
    get edit_seller_weekly_offer_path(offer)
    assert_response :success
    patch seller_weekly_offer_path(offer), params: { revision: offer.revision, weekly_offer: {
      title: "Offre modifiée", body: "Contenu", week_starts_on: Date.current,
      orders_close_at: "#{10.days.from_now.in_time_zone('Paris').to_date}T12:00",
      product_ids: [ @product.id ], group_ids: [ @group.id ]
    } }
    assert_response :redirect
    get seller_weekly_offer_preview_path(offer)
    assert_response :success
    token = css_select("input[name=token]").first["value"]
    post seller_weekly_offer_publication_path(offer), params: { token: token }
    assert_response :redirect
    get seller_weekly_offer_path(offer)
    assert_response :success
    assert_select "a[href=?]", new_seller_weekly_offer_conversation_share_path(offer), count: 0
    get new_seller_weekly_offer_conversation_share_path(offer)
    assert_response :not_found
    post preview_seller_weekly_offer_conversation_share_path(offer), params: { weekly_offer_share: { group_ids: [ @group.id ] } }
    assert_response :not_found
    post confirm_seller_weekly_offer_conversation_share_path(offer), params: { token: "invalid" }
    assert_response :not_found
    get seller_group_requests_path
    assert_response :not_found
    post accept_seller_group_request_path(123)
    assert_response :not_found
    post refuse_seller_group_request_path(123)
    assert_response :not_found
    post seller_weekly_offer_closure_path(offer)
    assert_response :redirect
    assert_equal "closed", offer.reload.status
    assert_equal %w[prepared prepared published closed], offer.weekly_offer_events.order(:id).pluck(:action)
    assert_equal [ staff.id ], offer.weekly_offer_events.distinct.pluck(:actor_id)
    assert_equal [ session_id ], offer.weekly_offer_events.distinct.pluck(:session_id)
    membership.permissions.where(permission: "group_offers").delete_all
    get seller_weekly_offers_path
    assert_response :not_found
    get seller_weekly_offer_path(offer)
    assert_response :not_found
    post seller_weekly_offer_closure_path(offer)
    assert_response :not_found
  end

  test "membership access stays independent and rights cannot be combined between shops" do
    membership = ShopStaffMembership.create!(shop: @shop, user: @member, accepted_at: Time.current)
    membership.permissions.create!(shop: @shop, permission: "group_offers", granted_by: @seller, granted_at: Time.current)
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: @offer).fetch(:token)
    WeeklyOfferWorkflow.publish!(actor: @seller, offer: @offer, token: token)
    @member.update!(seller: true)
    application = SellerApplication.create!(user: @member, status: "accepted")
    Shop.create!(user: @member, seller_application: application, name: "Boutique prioritaire")
    sign_in_as(@member)
    get seller_weekly_offer_path(@offer)
    assert_redirected_to shop_selection_path
    get group_weekly_offer_path(@group, @offer)
    assert_response :success
    assert_includes response.body, @offer.title
  end

  test "withdrawing offer permission after preview prevents editing and publication without side effects" do
    staff = User.create!(email_address: "withdrawn-offer@example.com", password: "password", email_verified_at: Time.current)
    membership = ShopStaffMembership.create!(shop: @shop, user: staff, accepted_at: Time.current)
    %w[group_offers catalog].each do |permission|
      membership.permissions.create!(shop: @shop, permission: permission, granted_by: @seller, granted_at: Time.current)
    end
    sign_in_as(staff)
    get edit_seller_weekly_offer_path(@offer)
    assert_response :success
    get seller_weekly_offer_preview_path(@offer)
    assert_response :success
    token = css_select("input[name=token]").first["value"]
    membership.permissions.where(permission: "group_offers").delete_all
    before = [ @offer.reload.attributes, @offer.weekly_offer_items.pluck(:id, :product_id),
      @offer.weekly_offer_targets.pluck(:id, :group_id), @offer.weekly_offer_events.count, ActionMailer::Base.deliveries.size ]

    patch seller_weekly_offer_path(@offer), params: { revision: @offer.revision, weekly_offer: {
      title: "Refusé", body: "Contenu", week_starts_on: Date.current,
      orders_close_at: "2030-07-01T10:00", product_ids: [ @product.id ], group_ids: [ @group.id ]
    } }
    assert_response :not_found
    post seller_weekly_offer_publication_path(@offer), params: { token: token }
    assert_response :not_found
    assert_equal before, [ @offer.reload.attributes, @offer.weekly_offer_items.pluck(:id, :product_id),
      @offer.weekly_offer_targets.pluck(:id, :group_id), @offer.weekly_offer_events.count, ActionMailer::Base.deliveries.size ]
  end

  test "a group member without offer permission keeps member access but cannot see seller history" do
    staff = ShopStaffMembership.create!(shop: @shop, user: @member, accepted_at: Time.current)
    staff.permissions.create!(shop: @shop, permission: "catalog", granted_by: @seller, granted_at: Time.current)
    token = WeeklyOfferWorkflow.preview!(actor: @seller, offer: @offer).fetch(:token)
    WeeklyOfferWorkflow.publish!(actor: @seller, offer: @offer, token: token)
    sign_in_as(@member)
    get seller_weekly_offers_path
    assert_response :not_found
    get seller_weekly_offer_path(@offer)
    assert_response :not_found
    get group_weekly_offer_path(@group, @offer)
    assert_response :success
    assert_includes response.body, @offer.title
  end
end
