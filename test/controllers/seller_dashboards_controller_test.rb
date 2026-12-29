require "test_helper"

class SellerDashboardsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @other_owner = users(:two)
    @shop = create_shop(@owner, "Ferme A")
    @other_shop = create_shop(@other_owner, "Ferme B")
    @staff = User.create!(email_address: "dashboard-staff@example.com", password: "password", email_verified_at: Time.current)
    @membership = add_staff(@shop)
    @other_membership = add_staff(@other_shop)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "requires a session and a valid shop without silently switching" do
    get seller_dashboard_path
    assert_redirected_to new_session_path
    outsider = User.create!(email_address: "dashboard-outsider@example.com", password: "password", email_verified_at: Time.current)
    sign_in_as(outsider)
    get seller_dashboard_path
    assert_response :not_found

    sign_in_as(@staff)
    get seller_dashboard_path
    assert_redirected_to shop_selection_path
    assert_nil Current.session.reload.selected_shop_id
  end

  test "an active collaborator with no permissions sees an empty dashboard" do
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_response :success
    assert_select "h1", I18n.t("seller_dashboard.title")
    assert_select "[data-dashboard-section]", count: 0
    assert_select "p", I18n.t("seller_dashboard.empty")
    assert_includes response.headers["Cache-Control"], "no-store"
    get seller_orders_path
    assert_response :not_found
  end

  test "each permission opens only its own blocks and withdrawal applies immediately" do
    sign_in_to(@shop)
    expected = {
      "catalog" => %w[catalog], "stock" => %w[stock], "orders" => %w[orders],
      "deliveries" => %w[deliveries], "messaging" => %w[messaging], "communications" => %w[communications],
      "group_offers" => %w[group_offers], "professional_customers" => %w[professional_customers],
      "staff" => %w[staff], "payments" => [], "exports" => []
    }
    expected.each do |permission, sections|
      grant(@membership, permission)
      get seller_dashboard_path
      assert_response :success, permission
      assert_equal sections.sort, css_select("[data-dashboard-section]").map { _1["data-dashboard-section"] }.sort, permission
      ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission:).destroy! }
      get seller_dashboard_path
      assert_select "[data-dashboard-section]", count: 0
    end
    grant(@membership, "professional_customers")
    grant(@membership, "invoice_drafts")
    get seller_dashboard_path
    assert_equal %w[invoice_drafts professional_customers], css_select("[data-dashboard-section]").map { _1["data-dashboard-section"] }.sort
  end

  test "counts only the selected shop with distinct stock thresholds and authorized domains" do
    %w[orders stock professional_customers invoice_drafts].each { grant(@membership, _1) }
    add_order(@shop, @other_owner, "a")
    add_order(@other_shop, @owner, "b")
    add_inventory(@shop, "Épuisé", 5, 2, 3, 5)
    add_inventory(@shop, "Faible", 5, 1, 2, 2)
    add_inventory(@shop, "Sans seuil", 1, 0, 0, nil)
    ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Non suivi") }
    add_inventory(@other_shop, "Autre boutique", 0, 0, 0, 0)
    add_draft(@shop, "draft-a")
    add_draft(@other_shop, "draft-b")

    sign_in_to(@shop)
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=orders]", text: /1 nouvelle commande/
    assert_select "[data-dashboard-section=stock]", text: /1 produit en rupture/
    assert_select "[data-dashboard-section=stock]", text: /1 produit en stock faible, hors rupture/
    assert_select "[data-dashboard-section=invoice_drafts]", text: /1 brouillon en préparation/
    assert_select "[data-dashboard-section=group_requests]", count: 0
    assert_select "a[href=?]", seller_orders_path
    assert_select "a[href=?]", seller_product_inventories_path
  end

  test "preparing orders count follows selected shop, permission and withdrawal" do
    grant(@membership, "orders")
    grant(@other_membership, "orders")
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders]", text: /0 commande en préparation/

    %w[submitted accepted preparing preparing ready in_delivery delivered refused cancelled].each_with_index do |status, index|
      add_order(@shop, @other_owner, "status-#{index}", status:)
    end
    add_order(@other_shop, @owner, "other-preparing", status: "preparing")

    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=orders]", text: /1 nouvelle commande/
    assert_select "[data-dashboard-section=orders]", text: /2 commandes en préparation/

    select_shop(@other_shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders]", text: /1 commande en préparation/
    select_shop(@shop)
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "orders").destroy! }
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=orders]", count: 0
    assert_no_match(/commandes? en préparation/, response.body)
  end

  test "ready orders count excludes other states and follows shop, permission and revocation" do
    grant(@membership, "orders")
    grant(@other_membership, "orders")
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders] p", text: "0 commande prête"

    %w[submitted accepted preparing ready ready in_delivery delivered refused cancelled].each_with_index do |status, index|
      add_order(@shop, @other_owner, "ready-state-#{index}", status:)
    end
    add_order(@other_shop, @owner, "ready-other", status: "ready")
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=orders] p", text: "2 commandes prêtes"
    assert_select "[data-dashboard-section=orders] p", count: 3
    select_shop(@other_shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders] p", text: "1 commande prête"
    select_shop(@shop)

    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "orders").destroy! }
    grant(@membership, "deliveries")
    grant(@membership, "payments")
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=orders]", count: 0
    assert_no_match(/commandes? prêtes?/, response.body)

    grant(@membership, "orders")
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders] p", text: "2 commandes prêtes"
    ActsAsTenant.with_tenant(@shop) { @membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner) }
    get seller_dashboard_path
    assert_redirected_to shop_selection_path
    assert_no_match(/commandes? prêtes?/, response.body)
  end

  test "unarchived professional customer count is isolated and follows selected shop" do
    grant(@membership, "professional_customers")
    grant(@other_membership, "professional_customers")
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=professional_customers] p", text: "0 fiche professionnelle non archivée"

    ActsAsTenant.with_tenant(@shop) do
      ProfessionalCustomer.create!(name: "Private customer A", reference: "PRIVATE-A", created_at: 2.years.ago)
      ProfessionalCustomer.create!(name: "Private customer B")
      ProfessionalCustomer.create!(name: "Archived customer", archived_at: Time.current)
    end
    ActsAsTenant.with_tenant(@other_shop) { ProfessionalCustomer.create!(name: "Other shop customer") }

    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=professional_customers] p", text: "2 fiches professionnelles non archivées"
    assert_select "[data-dashboard-section=professional_customers] p", count: 1
    assert_no_match(/Private customer|PRIVATE-A|Archived customer|Other shop customer/, response.body)
    assert_includes response.headers["Cache-Control"], "no-store"
    select_shop(@other_shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=professional_customers] p", text: "1 fiche professionnelle non archivée"
    select_shop(@shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=professional_customers] p", text: "2 fiches professionnelles non archivées"
  end

  test "professional customer count requires its permission and disappears on revocation" do
    ActsAsTenant.with_tenant(@shop) { ProfessionalCustomer.create!(name: "Restricted customer") }
    grant(@membership, "exports")
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=professional_customers]", count: 0

    grant(@membership, "professional_customers")
    get seller_dashboard_path
    assert_select "[data-dashboard-section=professional_customers] p", text: "1 fiche professionnelle non archivée"
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "professional_customers").destroy! }
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=professional_customers]", count: 0
    assert_no_match(/fiche professionnelle non archivée/, response.body)

    grant(@membership, "professional_customers")
    get seller_dashboard_path
    assert_select "[data-dashboard-section=professional_customers] p", text: "1 fiche professionnelle non archivée"
    ActsAsTenant.with_tenant(@shop) { @membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner) }
    get seller_dashboard_path
    assert_redirected_to shop_selection_path
    assert_no_match(/fiche professionnelle non archivée/, response.body)
  end

  test "closing shop hides professional customer count from owner and rejects collaborator" do
    ActsAsTenant.with_tenant(@shop) { ProfessionalCustomer.create!(name: "Closed shop customer") }
    grant(@membership, "professional_customers")
    sign_in_as(@owner)
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=professional_customers] p", text: "1 fiche professionnelle non archivée"
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=professional_customers] p", text: "1 fiche professionnelle non archivée"

    @shop.update!(closed_at: Time.current)
    get seller_dashboard_path
    assert_redirected_to shop_selection_path
    assert_no_match(/fiche professionnelle non archivée/, response.body)
    sign_in_as(@owner)
    get seller_dashboard_path
    assert_response :success
    assert_select "p", I18n.t("shop_selection.closed_history")
    assert_select "[data-dashboard-section=professional_customers]", count: 0
    assert_no_match(/fiche professionnelle non archivée/, response.body)
  end

  test "owner sees preparing and ready orders in closed shop history" do
    add_order(@shop, @other_owner, "closed-preparing", status: "preparing")
    add_order(@other_shop, @owner, "closed-other", status: "preparing")
    add_order(@shop, @other_owner, "closed-ready", status: "ready")
    add_order(@other_shop, @owner, "closed-other-ready", status: "ready")
    sign_in_as(@owner)
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=orders]", text: /1 commande en préparation/
    assert_select "[data-dashboard-section=orders] p", text: "1 commande prête"

    @shop.update!(closed_at: Time.current)
    @owner.update!(seller: false)
    get seller_dashboard_path
    assert_response :success
    assert_select "p", I18n.t("shop_selection.closed_history")
    assert_select "[data-dashboard-section=orders]", text: /1 commande en préparation/
    assert_select "[data-dashboard-section=orders] p", text: "1 commande prête"
  end

  test "closing shop removes collaborator access to preparing and ready order counts" do
    grant(@membership, "orders")
    add_order(@shop, @other_owner, "staff-closed", status: "preparing")
    add_order(@shop, @other_owner, "staff-closed-ready", status: "ready")
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders]", text: /1 commande en préparation/
    assert_select "[data-dashboard-section=orders] p", text: "1 commande prête"

    @shop.update!(closed_at: Time.current)
    get seller_dashboard_path
    assert_redirected_to shop_selection_path
    assert_no_match(/commandes? en préparation/, response.body)
    assert_no_match(/commandes? prêtes?/, response.body)
  end

  test "owner sees only own pending group requests and closed shop history stays available" do
    ActsAsTenant.with_tenant(@shop) do
      GroupRequest.create!(requested_by: @other_owner, representative_name: "Camille",
        representative_role: "Responsable", group_name: "Groupe A")
    end
    sign_in_as(@owner)
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=group_requests]", text: /1 demande en attente/
    assert_select "[data-dashboard-section=staff]"

    @shop.update!(closed_at: Time.current)
    @owner.update!(seller: false)
    get seller_dashboard_path
    assert_response :success
    assert_select "p", I18n.t("shop_selection.closed_history")
    assert_select "[data-dashboard-section=orders]"
    assert_select "[data-dashboard-section=invoice_drafts]"
    assert_select "[data-dashboard-section=stock]", count: 0
    assert_select "[data-dashboard-section=group_requests]", count: 0
  end

  test "unread message notifications are personal, readable and limited to the selected shop" do
    grant(@membership, "messaging")
    grant(@other_membership, "messaging")
    sign_in_to(@shop)
    unread = message_notice(@shop, @other_owner, "unread")
    read = message_notice(@shop, @other_owner, "read")
    read.mark_read!
    select_shop(@other_shop)
    other_shop_notice = message_notice(@other_shop, @owner, "other")
    select_shop(@shop)

    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=messaging]", text: /1 notification de message non lue/
    assert_nil unread.reload.read_at
    assert_not_nil read.reload.read_at
    assert_nil other_shop_notice.reload.read_at

    unread.message_notification.message.update!(status: "hidden")
    get seller_dashboard_path
    assert_select "[data-dashboard-section=messaging]", text: /0 notification/
    assert_nil unread.reload.read_at

    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "messaging").destroy! }
    get seller_dashboard_path
    assert_select "[data-dashboard-section=messaging]", count: 0
  end

  test "switching A to B and back does not combine permissions and revocation prevents access" do
    grant(@membership, "orders")
    grant(@other_membership, "stock")
    sign_in_to(@shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders]"
    assert_select "[data-dashboard-section=stock]", count: 0

    select_shop(@other_shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=stock]"
    assert_select "[data-dashboard-section=orders]", count: 0

    select_shop(@shop)
    get seller_dashboard_path
    assert_select "[data-dashboard-section=orders]"
    assert_select "[data-dashboard-section=stock]", count: 0
    ActsAsTenant.with_tenant(@shop) { @membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner) }
    get seller_dashboard_path
    assert_redirected_to shop_selection_path
    assert_nil Current.session.reload.selected_shop_id
  end

  test "stock counter queries do not grow with the number of products" do
    grant(@membership, "stock")
    sign_in_to(@shop)
    baseline = select_count { get seller_dashboard_path }
    15.times { |index| add_inventory(@shop, "Produit #{index}", 1, 0, 0, 2) }
    queries = select_count { get seller_dashboard_path }
    assert_response :success
    assert_select "[data-dashboard-section=stock]", text: /15 produits en stock faible/
    assert_operator queries, :<=, baseline + 1
  end

  test "recent orders and stock alerts are paginated and limited to the selected shop and permission" do
    %w[orders stock].each { grant(@membership, _1) }
    5.times do |index|
      add_order(@shop, @other_owner, "recent-#{index}")
      add_inventory(@shop, "Alerte #{index}", 1, 0, 0, 1)
    end
    add_order(@other_shop, @owner, "other-recent")
    add_inventory(@other_shop, "Stock autre boutique", 0, 0, 0, 0)
    add_inventory(@shop, "Stock normal", 5, 0, 0, 1)
    sign_in_to(@shop)

    get seller_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=seller-recent-orders] [role=region][tabindex='0'] table tbody tr", count: 4
    assert_select "section[aria-labelledby=seller-stock-alerts] tbody tr", count: 4
    assert_select "nav[aria-label=?] a", I18n.t("seller_dashboard.orders_pages")
    assert_select "nav[aria-label=?] a", I18n.t("seller_dashboard.stock_pages")
    assert_no_match(/Stock autre boutique|Stock normal/, response.body)
    assert_select "aside nav a[href=?]", seller_orders_path
    assert_select "aside nav a[href=?]", seller_product_inventories_path
    assert_select "aside nav a[href=?]", seller_products_path, count: 0

    get seller_dashboard_path, params: { orders_page: 2, stock_page: 2 }
    assert_select "section[aria-labelledby=seller-recent-orders] tbody tr", count: 1
    assert_select "section[aria-labelledby=seller-stock-alerts] tbody tr", count: 1

    ActsAsTenant.with_tenant(@shop) do
      @membership.permissions.where(permission: %w[orders stock]).destroy_all
    end
    get seller_dashboard_path
    assert_select "section[aria-labelledby=seller-recent-orders]", count: 0
    assert_select "section[aria-labelledby=seller-stock-alerts]", count: 0
    assert_select "aside nav a[href=?]", seller_orders_path, count: 0
    assert_select "aside nav a[href=?]", seller_product_inventories_path, count: 0
    assert_no_match(/Alerte [0-4]/, response.body)
  end

  test "stock-only collaborator sees alerts without order or catalog information" do
    grant(@membership, "stock")
    inventory = add_inventory(@shop, "Stock autorisé", 0, 0, 0, nil)
    specialized = add_inventory(@shop, "Stock sans tarif de base", 0, 0, 0, nil)
    ActsAsTenant.with_tenant(@shop) do
      inventory.product.price_rules.create!(shop: @shop, created_by: @owner, price_cents: 432)
      specialized.product.update!(unit_code: "kg", minimum_quantity: "0.001", quantity_step: "0.001",
        tax_rate_percent: 20, tax_treatment: "taxable")
      specialized.product.price_rules.create!(shop: @shop, created_by: @owner, price_cents: 765, customer_type: "individual")
      specialized.product.price_rules.create!(shop: @shop, created_by: @owner, price_cents: 120, customer_type: "professional",
        minimum_quantity: "2.5", price_basis: "ttc", gross_unit_ht_cents: 100)
      specialized.product.price_rules.create!(shop: @shop, created_by: @owner, price_cents: 999, customer_type: "group")
        .update!(superseded_at: Time.current)
    end
    other_inventory = add_inventory(@other_shop, "Stock privé", 0, 0, 0, nil)
    ActsAsTenant.with_tenant(@other_shop) do
      other_inventory.product.price_rules.create!(shop: @other_shop, created_by: @other_owner,
        price_cents: 888, customer_type: "group")
    end
    add_order(@shop, @other_owner, "stock-only")
    sign_in_to(@shop)

    get seller_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=seller-stock-alerts]", text: /Stock autorisé/
    assert_select "section[aria-labelledby=seller-stock-alerts] th", text: I18n.t("seller_dashboard.price_column"), count: 0
    assert_no_match(/Stock privé|€/, response.body)
    assert_select "section[aria-labelledby=seller-recent-orders]", count: 0
    assert_select "aside nav a[href=?]", seller_products_path, count: 0

    grant(@membership, "catalog")
    get seller_dashboard_path
    assert_select "section[aria-labelledby=seller-stock-alerts] th", text: I18n.t("seller_dashboard.price_column"), count: 1
    assert_select "section[aria-labelledby=seller-stock-alerts]", text: /Tarif de base.*4,32.*Inconnue/
    assert_select "section[aria-labelledby=seller-stock-alerts] tbody tr", text: /Stock sans tarif de base.*Tarif de base non renseigné/m
    assert_select "section[aria-labelledby=seller-stock-alerts] tbody tr", text: /Tarif particulier.*7,65.*Inconnue/m
    assert_select "section[aria-labelledby=seller-stock-alerts] tbody tr", text: /Tarif professionnel par quantité.*1,20.*TTC.*2\.5 kg/m
    assert_no_match(/9,99|8,88/, response.body)
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "catalog").destroy! }
    get seller_dashboard_path
    assert_no_match(/4,32|7,65|1,20|Tarif de base|Tarif particulier/, response.body)
  end

  test "recent orders distinguish requested slots from confirmed planned fulfillment" do
    grant(@membership, "orders")
    start_time = 3.days.from_now.change(usec: 0)
    end_time = start_time + 1.hour
    confirmed_time = start_time + 30.minutes
    slot = { "starts_at" => start_time.iso8601(6), "ends_at" => end_time.iso8601(6) }
    add_order(@shop, @other_owner, "requested", summary: { "slot" => slot })
    add_order(@shop, @other_owner, "confirmed", status: "accepted", summary: { "slot" => slot },
      confirmed_fulfillment_at: confirmed_time, confirmed_fulfillment: { "slot" => slot })
    add_order(@shop, @other_owner, "unknown")
    sign_in_to(@shop)

    get seller_dashboard_path
    assert_response :success
    assert_select "section[aria-labelledby=seller-recent-orders] tbody tr", text: /Créneau demandé.*non confirmé/m, count: 1
    assert_select "section[aria-labelledby=seller-recent-orders] tbody tr", text: /Remise prévue confirmée/m, count: 1
    assert_includes response.body, I18n.l(confirmed_time.in_time_zone("Paris"), format: :short)
    assert_no_match(/Remise réelle/, response.body)
  end

  private
    def select_count
      count = 0
      callback = ->(*, payload) { count += 1 if payload[:sql].match?(/\A\s*SELECT\b/i) && payload[:name] != "SCHEMA" }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      count
    end

    def create_shop(owner, name)
      owner.update!(seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      Shop.create!(user: owner, seller_application: application, name:)
    end

    def add_staff(shop)
      ActsAsTenant.with_tenant(shop) { ShopStaffMembership.create!(user: @staff, accepted_at: Time.current) }
    end

    def grant(membership, permission)
      ActsAsTenant.with_tenant(membership.shop) do
        membership.permissions.create!(permission:, granted_by: membership.shop.user, granted_at: Time.current)
      end
    end

    def sign_in_to(shop)
      sign_in_as(@staff)
      Current.session.update!(selected_shop_id: shop.id, shop_context_version: 1)
      @staff_session = Current.session
    end

    def select_shop(shop)
      patch shop_selection_path, params: { shop_selection: {
        shop_id: shop.id, version: Current.session.reload.shop_context_version
      } }
      assert_response :see_other
    end

    def add_order(shop, buyer, key, status: "submitted", **attributes)
      ActsAsTenant.with_tenant(shop) do
        point = FulfillmentPoint.create!(name: "Retrait", mode: "pickup", location: "Cour")
        slot = point.fulfillment_slots.create!(shop:, starts_at: 2.days.from_now,
          ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 1)
        Order.create!(user: buyer, fulfillment_slot: slot, submission_key: key, summary_digest: "digest",
          summary: { point: { mode: "pickup" } }, subtotal_cents: 0, fee_cents: 0, total_cents: 0,
          status:, fulfillment_confirmation_required: status == "submitted", **attributes)
      end
    end

    def add_inventory(shop, name, on_hand, reserved, allocated, threshold)
      ActsAsTenant.with_tenant(shop) do
        product = Product.create!(name:)
        ProductInventory.create!(product:, on_hand_quantity: on_hand, reserved_quantity: reserved,
          allocated_quantity: allocated, low_stock_threshold: threshold)
      end
    end

    def add_draft(shop, key)
      ActsAsTenant.with_tenant(shop) do
        InvoiceDraft.create!(month: Date.current.beginning_of_month, preparation_key: key)
      end
    end

    def message_notice(shop, author, key)
      Current.reset
      Current.session = @staff_session.reload
      conversation = Conversation.create!(scope_kind: "shop", shop:, created_by: author, subject: "Échange #{key}")
      message = conversation.messages.create!(author:, body: "Message", idempotency_key: key, published_at: Time.current)
      notification = MessageNotification.create!(message:, recipient: @staff)
      PersonalNotification.find_by!(message_notification: notification)
    end
end
