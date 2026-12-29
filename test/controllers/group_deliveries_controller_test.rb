require "test_helper"

class GroupDeliveriesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_checkout_flag = Rails.configuration.x.order_checkout_enabled
    Rails.configuration.x.order_checkout_enabled = true
    @seller = create_user("seller", seller: true)
    @buyer = create_user("buyer")
    @member = create_user("member")
    @outsider = create_user("outsider")
    @other_seller = create_user("other-seller", seller: true)
    @shop = create_shop(@seller, "Boutique des livraisons")
    create_shop(@other_seller, "Boutique étrangère")
    Current.session = @seller.sessions.create!
    in_shop do
      @product = Product.create!(name: "Pommes de groupe", unit_code: "piece",
        minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00", "group" => "1.80" })
      ProductInventory.adjust!(product: @product, quantity: 50, movement_type: "receipt", reason: "Réception", actor: @seller)
      @point = FulfillmentPoint.create!(name: "Cour commune", mode: "pickup", location: "Adresse commune")
      @slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: 3.days.from_now.beginning_of_hour,
        ends_at: 3.days.from_now.beginning_of_hour + 2.hours, closes_at: 2.days.from_now, capacity: 20)
      @target_slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: 4.days.from_now.beginning_of_hour,
        ends_at: 4.days.from_now.beginning_of_hour + 2.hours, closes_at: 2.days.from_now, capacity: 20)
      @group = Group.create!(name: "Nom historique du groupe")
      @group.group_memberships.create!(user: @buyer, role: "primary", joined_at: Time.current)
      @group.group_memberships.create!(user: @member, role: "member", joined_at: Time.current)
      @group.update!(status: "active")
      Current.session = @buyer.sessions.create!
      GroupWorkflow.update_group!(actor: @buyer, group: @group, attributes: { fulfillment_point_id: @point.id })
      @offer = WeeklyOffer.create!(created_by: @seller, title: "Offre des livraisons", body: "Sélection à composer",
        week_starts_on: Date.current.beginning_of_week, orders_close_at: 1.day.from_now)
      @offer.weekly_offer_items.create!(shop: @shop, product: @product)
      @offer.weekly_offer_targets.create!(shop: @shop, group: @group)
      WeeklyOffer.where(id: @offer.id).update_all(status: "published", published_at: Time.current)
      @offer.reload
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @product, quantity: 1)
    end
    Current.reset
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_checkout_flag
    Current.reset
  end

  test "seller confirms an explicit admin point and Paris local time without accepting orders" do
    sign_in_as(@seller)
    assert_no_difference -> { in_shop { GroupDelivery.count } } do
      get new_group_delivery_path(group_id: @group.id)
    end
    assert_response :success
    assert_select "label[for^=group_delivery_slot_id_]", minimum: 1
    assert_difference -> { in_shop { GroupDelivery.count } }, 1 do
      post group_deliveries_path(group_id: @group.id), params: {
        group_delivery: { weekly_offer_id: @offer.id, slot_id: @slot.id, final_at: local_time(@slot) }
      }
    end
    delivery = in_shop { GroupDelivery.order(:id).last }
    assert_redirected_to group_delivery_path(delivery)
    assert_equal @slot.starts_at, in_shop { delivery.current_version.final_fulfillment_at }
    assert_equal "confirmed", delivery.status

    sign_in_as(@buyer)
    assert_no_difference -> { in_shop { GroupDelivery.count } } do
      post group_deliveries_path(group_id: @group.id), params: {
        group_delivery: { weekly_offer_id: @offer.id, slot_id: @slot.id, final_at: local_time(@slot) }
      }
    end
    assert_response :forbidden
  end

  test "a deliveries collaborator can plan and change delivery terms without seeing private orders" do
    staff = create_user("delivery-staff")
    invitation = begin
      Current.session = @seller.sessions.create!
      ShopStaffWorkflow.new(actor: @seller, shop: @shop).invite!(email: staff.email_address, permissions: %w[deliveries])
    end
    token = ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1]
    assert invitation && token
    Current.session = staff.sessions.create!
    membership = ShopStaffWorkflow.accept!(actor: staff, token:)

    sign_in_as(staff)
    get new_group_delivery_path(group_id: @group.id)
    assert_response :success
    assert_select "a[href=?]", group_path(@group, anchor: "group-point"), count: 0
    assert_select "a[href=?]", seller_fulfillment_point_path(@point)
    get seller_fulfillment_point_path(@point)
    assert_response :success
    post group_deliveries_path(group_id: @group.id), params: {
      group_delivery: { weekly_offer_id: @offer.id, slot_id: @slot.id, final_at: local_time(@slot) }
    }
    delivery = in_shop { GroupDelivery.order(:id).last }
    assert_redirected_to group_delivery_path(delivery)
    assert_equal "confirmed", in_shop { delivery.reload.status }

    order = submit_order(@member, delivery)
    assert GroupDeliveryPolicy.new(staff, delivery).propose?
    get group_group_deliveries_path(@group)
    assert_response :success
    assert_select "a[href=?]", group_delivery_path(delivery)
    assert_select "a[href=?]", group_path(@group), count: 0
    assert_select "a[href=?]", seller_fulfillment_points_path
    get seller_fulfillment_points_path
    assert_response :success
    get group_path(@group)
    assert_response :not_found
    get group_delivery_path(delivery)
    assert_response :success
    assert_select "a[href=?]", group_path(@group, anchor: "group-point"), count: 0
    assert_select "a[href=?]", seller_fulfillment_point_path(@point)
    assert_not_includes response.body, I18n.t("group_deliveries.private_orders")
    assert_select "a[href=?]", seller_order_path(order), count: 0
    assert_select "form[action=?]", group_delivery_proposals_path(delivery)
    get seller_order_path(order)
    assert_response :not_found

    post group_delivery_proposals_path(delivery), params: proposal_params
    assert_redirected_to group_delivery_path(delivery)
    event = in_shop { order.order_events.find_by!(action: "propose_group_delivery") }
    assert_equal staff.id, event.actor_id
    assert_equal "seller", event.actor_role

    proposal = in_shop { delivery.group_delivery_proposals.sole }
    other_staff = create_user("other-delivery-staff")
    other_shop = Shop.find_by!(user: @other_seller)
    ActsAsTenant.with_tenant(other_shop) do
      other_membership = ShopStaffMembership.create!(user: other_staff, accepted_at: Time.current)
      other_membership.permissions.create!(permission: "deliveries", granted_by: @other_seller, granted_at: Time.current)
    end
    sign_in_as(other_staff)
    assert_delivery_access_refused(delivery, proposal, order)

    sign_in_as(staff)
    staff_session = Current.session
    Current.session = @seller.sessions.create!
    ShopStaffWorkflow.new(actor: @seller, shop: @shop).update_permissions!(membership.id, [])
    Current.session = staff_session
    assert_delivery_access_refused(delivery, proposal, order)
  end

  test "invalid scheduling input gives an explicit error and creates no delivery" do
    sign_in_as(@seller)
    assert_no_difference -> { in_shop { GroupDelivery.count } } do
      post group_deliveries_path(group_id: @group.id), params: {
        group_delivery: { weekly_offer_id: @offer.id, slot_id: @slot.id, final_at: "invalid" }
      }
    end
    assert_redirected_to new_group_delivery_path(group_id: @group.id)
    assert_equal I18n.t("group_deliveries.unavailable"), flash[:alert]
  end

  test "seller acceptance preserves the exact UTC common time across an ambiguous Paris hour" do
    travel_to Time.utc(2027, 10, 29, 12) do
      final_at = Time.iso8601("2027-10-31T00:30:00.123456Z")
      delivery = in_shop do
        @slot.update!(starts_at: final_at.beginning_of_hour, ends_at: final_at.beginning_of_hour + 3.hours,
          closes_at: 1.day.from_now)
        WeeklyOffer.where(id: @offer.id).update_all(orders_close_at: 1.day.from_now)
        Current.session = @seller.sessions.create!
        GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
          slot_id: @slot.id, final_at: final_at.iso8601(6))
      end
      order = submit_order(@buyer, delivery)
      sign_in_as(@seller)
      get seller_order_path(order)
      assert_response :success
      assert_select "input[type=hidden][name='order_event[fulfillment_at]'][value='#{final_at.iso8601(6)}']", count: 1
      [ final_at + 1.second, final_at ].each do |time|
        post seller_order_events_path(order), params: {
          order_event: { action: "accept", idempotency_key: SecureRandom.uuid, fulfillment_at: time.iso8601(6) }
        }
        assert_redirected_to seller_order_path(order)
        if time == final_at
          assert_equal I18n.t("orders.workflow.saved"), flash[:notice]
          assert_equal final_at, in_shop { order.reload.confirmed_fulfillment_at }
        else
          assert_equal I18n.t("orders.workflow.invalid"), flash[:alert]
          assert_equal "submitted", in_shop { order.reload.status }
          assert_nil order.confirmed_fulfillment_at
        end
      end
    end
  end

  %w[2027-03-28 2027-10-31].each do |date|
    test "Paris DST local times on #{date} are rejected by scheduling and proposal endpoints" do
      starts_at = Time.iso8601("#{date}T00:00:00Z")
      travel_to starts_at - 2.days do
        in_shop do
          WeeklyOffer.where(id: @offer.id).update_all(orders_close_at: 5.days.from_now)
          @slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: starts_at,
            ends_at: starts_at + 4.hours, closes_at: 1.day.from_now, capacity: 20)
        end
        invalid_times = [ "#{date}T02:30", "#{date}T02:30:00.123" ]
        sign_in_as(@seller)
        invalid_times.each do |final_at|
          assert_no_difference -> { in_shop { GroupDelivery.count } } do
            post group_deliveries_path(group_id: @group.id), params: {
              group_delivery: { weekly_offer_id: @offer.id, slot_id: @slot.id, final_at: final_at }
            }
          end
          assert_redirected_to new_group_delivery_path(group_id: @group.id)
          assert_equal I18n.t("group_deliveries.unavailable"), flash[:alert]
        end

        delivery = create_delivery
        submit_order(@buyer, delivery)
        sign_in_as(@seller)
        invalid_times.each do |final_at|
          assert_no_difference -> { in_shop { GroupDeliveryProposal.count } } do
            post group_delivery_proposals_path(delivery), params: {
              group_delivery_proposal: { target_slot_id: @slot.id, final_at: final_at,
                reason: "Heure à vérifier", idempotency_key: SecureRandom.uuid }
            }
          end
          assert_redirected_to group_delivery_path(delivery)
          assert_equal I18n.t("group_deliveries.unavailable"), flash[:alert]
        end
      end
    end
  end

  test "members see planning only while seller commands stay private" do
    delivery = create_delivery
    order = submit_order(@member, delivery)
    sign_in_as(@buyer)
    get group_group_deliveries_path(@group)
    assert_response :success
    assert_select "a[href=?]", group_delivery_path(delivery)
    get group_delivery_path(delivery)
    assert_response :success
    assert_includes response.body, @point.location
    assert_not_includes response.body, @member.email_address
    assert_not_includes response.body, I18n.t("group_deliveries.private_orders")
    assert_select "a[href=?]", seller_order_path(order), count: 0
    assert_select "form[action=?]", group_delivery_proposals_path(delivery), count: 0
    post group_delivery_proposals_path(delivery), params: proposal_params
    assert_response :forbidden

    sign_in_as(@seller)
    get group_delivery_path(delivery)
    assert_response :success
    assert_select "a[href=?]", seller_order_path(order)
    assert_select "form[action=?]", group_delivery_proposals_path(delivery)
  end

  test "outsiders and another seller cannot read planning or mutate another tenant delivery" do
    delivery = create_delivery
    [ @outsider, @other_seller ].each do |actor|
      sign_in_as(actor)
      get group_delivery_path(delivery)
      assert_response :not_found
      get group_group_deliveries_path(@group)
      assert_response :not_found
      assert_no_difference -> { in_shop { GroupDeliveryProposal.count } } do
        post group_delivery_proposals_path(delivery), params: proposal_params
      end
      assert_response :not_found
    end
  end

  test "cart group selection is explicit and clearing it preserves professional context and lines" do
    delivery = create_delivery
    in_shop do
      Current.session = @buyer.sessions.create!
      @customer = ProfessionalCustomer.create!(name: "Cantine autorisée")
      contact = @customer.professional_contacts.create!(shop: @shop, name: "Destinataire",
        email_address: @buyer.email_address, functions: %w[ordering delivery billing])
      @customer.professional_customer_accesses.create!(shop: @shop, user: @buyer, can_order: true)
      ProfessionalCartContext.update!(cart: @cart, actor: @buyer, customer_id: @customer.id,
        contacts: { ordering_contact_id: contact.id, delivery_contact_id: contact.id, billing_contact_id: contact.id })
    end
    fields = %w[professional_customer_id ordering_contact_id delivery_contact_id billing_contact_id]
    original_context = in_shop { @cart.reload.attributes.slice(*fields) }
    sign_in_as(@buyer)
    get edit_cart_group_context_path(@cart)
    assert_response :success
    assert_nil in_shop { @cart.reload.group_delivery_id }
    patch cart_group_context_path(@cart), params: { group_context: { group_delivery_id: delivery.id } }
    assert_redirected_to edit_cart_group_context_path(@cart)
    assert_equal delivery.id, in_shop { @cart.reload.group_delivery_id }
    patch cart_group_context_path(@cart), params: { group_context: { group_delivery_id: "" } }
    assert_redirected_to edit_cart_group_context_path(@cart)
    assert_nil in_shop { @cart.reload.group_delivery_id }
    assert_equal original_context, in_shop { @cart.reload.attributes.slice(*fields) }
    assert_equal 1, in_shop { @cart.cart_items.count }
  end

  test "cart ownership and active membership are required and malformed choices never clear a selection" do
    delivery = create_delivery
    sign_in_as(@outsider)
    get edit_cart_group_context_path(@cart)
    assert_response :not_found
    patch cart_group_context_path(@cart), params: { group_context: { group_delivery_id: delivery.id } }
    assert_response :not_found
    sign_in_as(@buyer)
    patch cart_group_context_path(@cart), params: { group_context: { group_delivery_id: delivery.id } }
    patch cart_group_context_path(@cart), params: { group_context: { group_delivery_id: "0" } }
    assert_redirected_to edit_cart_group_context_path(@cart)
    assert_equal I18n.t("group_deliveries.cart_failed"), flash[:alert]
    assert_equal delivery.id, in_shop { @cart.reload.group_delivery_id }

    sign_in_as(@member)
    in_shop do
      @group.group_memberships.find_by!(user: @member).update!(status: "left", left_at: Time.current)
      @member_cart = Cart.create!(user: @member)
    end
    patch cart_group_context_path(@member_cart), params: { group_context: { group_delivery_id: delivery.id } }
    assert_redirected_to edit_cart_group_context_path(@member_cart)
    assert_equal I18n.t("group_deliveries.cart_failed"), flash[:alert]
    assert_nil in_shop { @member_cart.reload.group_delivery_id }
  end

  test "seller cart choices require their own active membership despite seller planning access" do
    delivery = create_delivery
    seller_cart = in_shop { Cart.create!(user: @seller) }
    sign_in_as(@seller)
    get edit_cart_group_context_path(seller_cart)
    assert_response :success
    assert_select "input[name='group_context[group_delivery_id]'][value='#{delivery.id}']", count: 0

    membership = in_shop { @group.group_memberships.create!(user: @seller, role: "member", joined_at: Time.current) }
    get edit_cart_group_context_path(seller_cart)
    assert_response :success
    assert_select "input[name='group_context[group_delivery_id]'][value='#{delivery.id}']", count: 1

    in_shop { membership.update!(status: "suspended", suspended_at: Time.current) }
    get edit_cart_group_context_path(seller_cart)
    assert_response :success
    assert_select "input[name='group_context[group_delivery_id]'][value='#{delivery.id}']", count: 0
  end

  test "a former member can answer their own order but cannot recover group pages or answer another order" do
    delivery = create_delivery
    own_order = submit_order(@buyer, delivery)
    former_order = submit_order(@member, delivery)
    proposal = create_proposal(delivery)
    in_shop do
      Current.session = @member.sessions.create!
      GroupWorkflow.leave!(actor: @member, membership: @group.group_memberships.find_by!(user: @member))
    end
    sign_in_as(@member)
    get group_delivery_path(delivery)
    assert_response :not_found
    get order_path(former_order)
    assert_response :success
    assert_select "form[action=?]", order_group_delivery_responses_path(former_order)
    post order_group_delivery_responses_path(own_order), params: {
      group_delivery_response: { proposal_id: proposal.id, decision: "accepted" }
    }
    assert_response :not_found
    post order_group_delivery_responses_path(former_order), params: {
      group_delivery_response: { proposal_id: proposal.id, decision: "accepted" }
    }
    assert_redirected_to order_path(former_order)
    in_shop do
      assert_equal "accepted", proposal.group_delivery_responses.find_by!(order: former_order).decision
      assert_equal "pending", proposal.reload.status
      assert_equal @slot.id, delivery.reload.current_version.fulfillment_slot_id
    end
  end

  test "denial keeps the agreed planning and a historical group name never comes from the live group" do
    delivery = create_delivery
    order = submit_order(@buyer, delivery)
    proposal = create_proposal(delivery)
    in_shop do
      Current.session = @buyer.sessions.create!
      GroupWorkflow.update_group!(actor: @buyer, group: @group, attributes: { name: "Nom remplacé" })
    end
    sign_in_as(@buyer)
    get order_path(order)
    assert_response :success
    assert_includes response.body, "Nom historique du groupe"
    assert_not_includes response.body, "Nom remplacé"
    post order_group_delivery_responses_path(order), params: {
      group_delivery_response: { proposal_id: proposal.id, decision: "denied" }
    }
    assert_redirected_to order_path(order)
    in_shop do
      assert_equal "denied", proposal.reload.status
      assert_equal @slot.id, delivery.reload.current_version.fulfillment_slot_id
    end
  end

  test "seller proposal endpoint parses Paris time and withdrawal does not move orders" do
    delivery = create_delivery
    submit_order(@buyer, delivery)
    sign_in_as(@seller)
    post group_delivery_proposals_path(delivery), params: proposal_params
    assert_redirected_to group_delivery_path(delivery)
    proposal = in_shop { delivery.group_delivery_proposals.sole }
    assert_equal @target_slot.starts_at, proposal.final_fulfillment_at
    delete group_delivery_proposal_path(delivery, proposal)
    assert_redirected_to group_delivery_path(delivery)
    in_shop do
      assert_equal "withdrawn", proposal.reload.status
      assert_equal @slot.id, delivery.reload.current_version.fulfillment_slot_id
    end
  end

  test "an occupied closed slot remains selectable for a common time revision" do
    delivery = create_delivery
    submit_order(@buyer, delivery)
    in_shop { @slot.update!(closes_at: 1.second.ago, active: false, capacity: 1) }
    sign_in_as(@seller)
    get group_delivery_path(delivery)
    assert_response :success
    assert_select "input[name='group_delivery_proposal[target_slot_id]'][value='#{@slot.id}']", count: 1
    post group_delivery_proposals_path(delivery), params: {
      group_delivery_proposal: { target_slot_id: @slot.id,
        final_at: (@slot.starts_at + 30.minutes).in_time_zone("Paris").strftime("%Y-%m-%dT%H:%M"),
        reason: "Nouvelle heure commune", idempotency_key: SecureRandom.uuid }
    }
    assert_redirected_to group_delivery_path(delivery)
    assert_equal "pending", in_shop { delivery.group_delivery_proposals.sole.status }
  end

  test "dispatch hides an earlier collective mode agreement and forged acceptance cannot bypass it" do
    in_shop do
      point = FulfillmentPoint.create!(name: "Livraison commune", mode: "delivery", location: "Adresse commune")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: @slot.starts_at,
        ends_at: @slot.ends_at, closes_at: @slot.closes_at, capacity: 20)
      Current.session = @buyer.sessions.create!
      GroupWorkflow.update_group!(actor: @buyer, group: @group, attributes: { fulfillment_point_id: point.id })
    end
    delivery = create_delivery
    order = submit_order(@buyer, delivery)
    in_shop do
      Current.session = @seller.sessions.create!
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: "accept", idempotency_key: SecureRandom.uuid,
        final_fulfillment: delivery.current_version.fulfillment,
        final_fulfillment_at: delivery.current_version.final_fulfillment_at.iso8601(6))
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: "prepare", idempotency_key: SecureRandom.uuid)
      Current.session = @buyer.sessions.create!
      GroupWorkflow.update_group!(actor: @buyer, group: @group, attributes: { fulfillment_point_id: @point.id })
    end
    proposal = create_proposal(delivery)
    in_shop do
      Current.session = @seller.sessions.create!
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: "dispatch", idempotency_key: SecureRandom.uuid)
    end
    sign_in_as(@buyer)
    get order_path(order)
    assert_response :success
    assert_select "button[value='accepted']", count: 0
    assert_select "button[value='denied']", count: 1
    assert_includes response.body, I18n.t("fulfillment.mode_change_after_dispatch")
    post order_group_delivery_responses_path(order), params: {
      group_delivery_response: { proposal_id: proposal.id, decision: "accepted" }
    }
    assert_redirected_to order_path(order)
    assert_equal I18n.t("group_deliveries.response_failed"), flash[:alert]
    in_shop do
      assert_equal "pending", proposal.group_delivery_responses.sole.decision
      assert_equal @slot.id, order.reload.fulfillment_slot_id
      assert_equal "in_delivery", order.status
      assert_equal 1, delivery.group_delivery_versions.count
    end
    sign_in_as(@seller)
    get seller_order_path(order)
    assert_response :success
    assert_includes response.body, I18n.t("fulfillment.mode_change_after_dispatch")
    assert_select "input[name='order_event[action]'][value='report_fulfillment_incident']", count: 1
  end

  test "checkout flag blocks collective and cart mutations but not scheduling pages" do
    delivery = create_delivery
    order = submit_order(@buyer, delivery)
    proposal = create_proposal(delivery)
    Rails.configuration.x.order_checkout_enabled = false
    sign_in_as(@seller)
    get group_delivery_path(delivery)
    assert_response :success
    assert_select "form[action=?]", group_delivery_proposals_path(delivery), count: 0
    post group_delivery_proposals_path(delivery), params: proposal_params
    assert_response :not_found
    delete group_delivery_proposal_path(delivery, proposal)
    assert_response :not_found
    sign_in_as(@buyer)
    patch cart_group_context_path(@cart), params: { group_context: { group_delivery_id: "" } }
    assert_response :not_found
    post order_group_delivery_responses_path(order), params: {
      group_delivery_response: { proposal_id: proposal.id, decision: "accepted" }
    }
    assert_response :not_found
    in_shop { assert_equal "pending", proposal.group_delivery_responses.sole.decision }
  end

  private
    def assert_delivery_access_refused(delivery, proposal, order)
      snapshot = in_shop { [ delivery.reload.attributes, proposal.reload.attributes, order.reload.attributes ] }
      writes = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        writes << sql if sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) &&
          !sql.match?(/\A\s*(INSERT INTO|UPDATE|DELETE FROM)\s+"sessions"/i)
      end
      assert_no_enqueued_jobs do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get group_delivery_path(delivery)
          assert_response :not_found
          delete group_delivery_proposal_path(delivery, proposal)
          assert_response :not_found
        end
      end
      assert_empty writes
      assert_equal snapshot, in_shop { [ delivery.reload.attributes, proposal.reload.attributes, order.reload.attributes ] }
    end

    def create_user(name, seller: false)
      User.create!(email_address: "group-delivery-#{name}@example.com", password: "password",
        email_verified_at: Time.current, seller: seller)
    end

    def create_shop(seller, name)
      application = SellerApplication.create!(user: seller, status: "accepted")
      Shop.create!(user: seller, seller_application: application, name: name)
    end

    def in_shop(&block)
      ActsAsTenant.with_tenant(@shop, &block)
    end

    def local_time(slot)
      slot.starts_at.in_time_zone("Paris").strftime("%Y-%m-%dT%H:%M")
    end

    def create_delivery
      Current.session = @seller.sessions.create!
      in_shop do
        GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
          slot_id: @slot.id, final_at: @slot.starts_at.iso8601(6))
      end
    end

    def submit_order(buyer, delivery)
      Current.session = buyer.sessions.create!
      in_shop do
        cart = Cart.find_or_create_by!(user: buyer)
        cart.cart_items.create!(product: @product, quantity: 1) if cart.cart_items.empty?
        GroupCartContext.update!(cart: cart, actor: buyer, delivery_id: delivery.id)
        preview = OrderSubmission.prepare!(actor: buyer, cart_id: cart.id, slot_id: @slot.id)
        OrderSubmission.call(actor: buyer, accepted_token: preview.fetch(:token))
      end
    end

    def create_proposal(delivery)
      Current.session = @seller.sessions.create!
      in_shop do
        GroupDeliveryWorkflow.propose!(actor: @seller, delivery: delivery, target_slot_id: @target_slot.id,
          final_at: @target_slot.starts_at.iso8601(6), reason: "Nouvelle tournée", idempotency_key: SecureRandom.uuid)
      end
    end

    def proposal_params
      { group_delivery_proposal: { target_slot_id: @target_slot.id, final_at: local_time(@target_slot),
        reason: "Nouvelle tournée", idempotency_key: SecureRandom.uuid } }
    end
end
