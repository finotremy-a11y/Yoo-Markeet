require "test_helper"

class AccessRegistryTest < ActiveSupport::TestCase
  test "every application route has exactly one explicit decision" do
    audit = AccessRegistry.audit(Rails.application.routes.routes)
    assert_empty audit[:unregistered], "Add these routes to config/access_registry.yml"
    assert_empty audit[:stale], "Remove these entries from config/access_registry.yml"
    assert_empty audit[:retargeted], "These entries point to another controller action"
  end

  test "a new route to a known action needs its own decision" do
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw do
      namespace :seller do
        resources :products, only: %i[index update]
        get "products/export", to: "products#index"
        post "products/:id/quick_update", to: "products#update"
      end
    end
    audit = AccessRegistry.audit(routes.routes)

    assert_equal [ "GET /seller/products/export(.:format)", "POST /seller/products/:id/quick_update(.:format)" ],
      audit[:unregistered]
    assert_empty audit[:retargeted]
  end

  test "a known verb and path pointing to another action is reported" do
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw { patch "seller/products/:id", to: "seller/products#publish" }
    audit = AccessRegistry.audit(routes.routes)

    assert_equal [ "PATCH /seller/products/:id(.:format)" ], audit[:retargeted]
  end

  test "verbs are distinct decisions" do
    patch = AccessRegistry.entries["PATCH /seller/products/:id(.:format)"]
    put = AccessRegistry.entries["PUT /seller/products/:id(.:format)"]
    assert patch && put
    assert_not_same patch, put
  end

  test "only the validated seller domains and explicitly mapped event actions are open to collaborators" do
    seller = AccessRegistry.entries.values.select { _1.to.start_with?("seller/") }
    assert_not_empty seller
    dashboard = seller.select(&:seller_access?)
    assert_equal [ "seller/dashboards#show" ], dashboard.map(&:to)
    opened = seller.select { _1.seller_permission? || _1.seller_action_permission? }
    reserved = seller - opened - dashboard
    assert reserved.all?(&:seller_owner_only?)
    by_controller = opened.select(&:seller_permission?).group_by { _1.to.split("#").first }
      .transform_values { _1.map(&:permission).uniq }
    assert_equal({
      "seller/fulfillment_points" => %w[deliveries], "seller/fulfillment_slots" => %w[deliveries],
      "seller/moderation_reviews" => %w[catalog], "seller/product_imports" => %w[catalog],
      "seller/product_import_previews" => %w[catalog], "seller/product_import_preview_pages" => %w[catalog],
      "seller/product_import_confirmations" => %w[catalog],
      "seller/orders" => %w[orders], "seller/billing_b2c_order_confirmations" => %w[orders],
      "seller/billing_b2c_handovers" => %w[deliveries],
      "seller/order_exports" => %w[exports],
      "seller/billing_synthetic_exports" => %w[exports],
      "seller/export_requests" => %w[exports],
      "seller/indicator_exports" => %w[exports],
      "seller/professional_customer_exports" => %w[exports],
      "seller/product_inventories" => %w[stock], "seller/products" => %w[catalog],
      "seller/professional_customers" => %w[professional_customers],
      "seller/professional_contacts" => %w[professional_customers],
      "seller/professional_addresses" => %w[professional_customers],
      "seller/professional_customer_accesses" => %w[professional_customers],
      "seller/invoice_drafts" => %w[invoice_drafts], "seller/invoice_draft_versions" => %w[invoice_drafts],
      "seller/invoice_draft_abandonments" => %w[invoice_drafts],
      "seller/billing_invoices" => %w[invoice_drafts], "seller/billing_credits" => %w[invoice_drafts],
      "seller/posts" => %w[communications],
      "seller/review_attachments" => %w[catalog], "seller/staff_invitations" => %w[staff],
      "seller/staff_members" => %w[staff], "seller/stock_movements" => %w[stock],
      "seller/weekly_offers" => %w[group_offers], "seller/weekly_offer_previews" => %w[group_offers],
      "seller/weekly_offer_publications" => %w[group_offers], "seller/weekly_offer_closures" => %w[group_offers]
    }, by_controller)
    assert_empty reserved.select { %w[catalog stock professional_customers invoice_drafts].include?(_1.future_permission) }
    assert_equal %w[GET PATCH PUT],
      opened.select { _1.to.start_with?("seller/product_inventories#") }.map { _1.key.split.first }.uniq.sort
    assert_equal "owner", AccessRegistry.entries["GET /seller/staff_events(.:format)"].future_permission
    event_route = AccessRegistry.entries.fetch("POST /seller/orders/:order_id/events(.:format)")
    assert event_route.seller_action_permission?
    assert_equal({
      "accept" => "orders", "refuse" => "orders", "prepare" => "orders", "mark_ready" => "orders",
      "accept_cancellation" => "orders", "deny_cancellation" => "orders", "propose_price_change" => "orders",
      "dispatch" => "deliveries", "deliver" => "deliveries", "mark_paid" => "payments", "correct_payment" => "payments"
    }, event_route.action_permissions)
    assert_nil event_route.action_permission_for("report_fulfillment_incident")
    assert_nil event_route.action_permission_for("unknown")
    owner_only = AccessRegistry.entries.values.select(&:seller_owner_only?)
    assert owner_only.all? { AccessRegistry::FUTURE_PERMISSIONS.include?(_1.future_permission) }
    assert_equal %w[accept index refuse].sort,
      owner_only.select { _1.to.start_with?("seller/group_requests#") }.map { _1.to.split("#").last }.sort
    assert owner_only.select { _1.to.start_with?("seller/group_requests#") }.all? { _1.future_permission == "owner" }
  end

  test "every seller controller resolves the seller context" do
    Rails.application.eager_load!
    controllers = ApplicationController.descendants.select { _1.name.start_with?("Seller::") } - [ Seller::BaseController ]
    assert_not_empty controllers
    assert controllers.all? { _1 < Seller::BaseController }, controllers.reject { _1 < Seller::BaseController }.inspect
  end
end
