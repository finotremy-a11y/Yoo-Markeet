require "ipaddr"
require "securerandom"

class DemoSeeds
  SELLER_EMAIL = "demo-vendeur@example.invalid".freeze
  BUYER_EMAIL = "demo-acheteur@example.invalid".freeze
  ADMIN_EMAIL = "demo-admin@example.invalid".freeze
  SHOP_MARKER = "Démonstration locale YooMarkeet — données fictives.".freeze
  PRODUCTS = [
    [ "Pommes de saison", "Fruits", "kg", "3.50" ],
    [ "Carottes de la ferme", "Légumes", "kg", "2.90" ],
    [ "Œufs plein air", "Œufs", "dozen", "4.80" ],
    [ "Fromage fermier", "Produits laitiers", "piece", "6.50" ],
    [ "Jus de pomme artisanal", "Boissons", "bottle", "3.80" ]
  ].freeze

  def self.run!(output: $stdout)
    new(output:).run!
  end

  def self.verify_environment!
    raise "Ce jeu de démonstration est réservé au développement." unless Rails.env.development?

    connection = ActiveRecord::Base.connection
    database = connection.select_value("SELECT current_database()")
    server = connection.select_value("SELECT inet_server_addr()")
    local = server.nil? || IPAddr.new(server).loopback?
    raise "La base doit être yoo_markeet_development sur la machine locale." unless database == "yoo_markeet_development" && local
    if ActiveRecord::Base.connection_pool.migration_context.needs_migration?
      raise "Des migrations sont en attente ; aucune migration ne sera appliquée."
    end
  end

  def initialize(output:)
    @output = output
  end

  def run!
    self.class.verify_environment!
    previous_mail_setting = ActionMailer::Base.perform_deliveries
    previous_adapter = ActiveJob::Base.queue_adapter
    ActionMailer::Base.perform_deliveries = false
    ActiveJob::Base.queue_adapter = :test

    result = User.transaction do
      ActiveRecord::Base.connection.execute("SELECT pg_advisory_xact_lock(62111027345001)")
      existing = existing_demo
      existing || create_demo!
    end
    print_result(result)
  ensure
    Current.reset
    ActionMailer::Base.perform_deliveries = previous_mail_setting unless previous_mail_setting.nil?
    ActiveJob::Base.queue_adapter = previous_adapter if previous_adapter
  end

  private
    def existing_demo
      users = User.where(email_address: [ SELLER_EMAIL, BUYER_EMAIL, ADMIN_EMAIL ]).index_by(&:email_address)
      return if users.empty?

      seller = users[SELLER_EMAIL]
      buyer = users[BUYER_EMAIL]
      admin = users[ADMIN_EMAIL]
      shop = seller&.shop
      unless seller && buyer && admin && shop&.description == SHOP_MARKER &&
          shop.seller_application&.accepted? && seller.seller? && seller.active? && buyer.active?
        raise "Conflit avec des comptes existants ou démonstration incomplète ; aucune donnée modifiée."
      end

      ActsAsTenant.with_tenant(shop) do
        orders = Order.where(user: buyer).joins(:order_events)
          .where(order_events: { idempotency_key: %w[demo-order-1-accept demo-order-2-accept] }).distinct.order(:id).to_a
        unless orders.size == 2 && Product.where(name: PRODUCTS.map(&:first)).count == PRODUCTS.size
          raise "Démonstration incomplète ; aucune donnée modifiée."
        end

        ensure_delivery_slot!(shop)
        { shop:, orders:, seller:, buyer:, admin:, passwords: nil }
      end
    end

    def create_demo!
      raise "Un administrateur plateforme existe déjà ; aucun compte ne sera remplacé." if User.exists?(platform_admin: true)

      passwords = [ SELLER_EMAIL, BUYER_EMAIL, ADMIN_EMAIL ].index_with { SecureRandom.alphanumeric(16) }
      seller = create_user!(SELLER_EMAIL, passwords.fetch(SELLER_EMAIL), seller: true)
      buyer = create_user!(BUYER_EMAIL, passwords.fetch(BUYER_EMAIL))
      admin = create_user!(ADMIN_EMAIL, passwords.fetch(ADMIN_EMAIL))
      application = SellerApplication.create!(user: seller, status: "accepted")
      shop = Shop.create!(user: seller, seller_application: application, name: "Ferme des Prés — Démonstration",
        description: SHOP_MARKER, city: "Albi", postal_code: "81000")
      seller_session = seller.sessions.create!(selected_shop_id: shop.id, shop_context_version: 1)
      buyer_session = buyer.sessions.create!

      orders = ActsAsTenant.with_tenant(shop) do
        Current.session = seller_session
        products = create_products!(seller)
        slot = create_slot!(shop)
        ensure_delivery_slot!(shop)
        cart = Cart.create!(user: buyer)
        orders = 2.times.map do |index|
          Current.session = buyer_session
          cart.cart_items.create!(product: products.fetch(index), quantity: 1)
          cart.cart_items.create!(product: products.fetch(index + 2), quantity: 1)
          preview = OrderSubmission.prepare!(actor: buyer, cart_id: cart.id, slot_id: slot.id)
          order = OrderSubmission.call(actor: buyer, accepted_token: preview.fetch(:token))
          Current.session = seller_session
          OrderWorkflow.call(order_id: order.id, actor: seller, action: "accept",
            idempotency_key: "demo-order-#{index + 1}-accept",
            final_fulfillment_at: order.summary.fetch("slot").fetch("starts_at"),
            final_fulfillment: order.summary.slice("point", "slot_id", "slot"))
          if index == 1
            OrderWorkflow.call(order_id: order.id, actor: seller, action: "prepare", idempotency_key: "demo-order-2-prepare")
          end
          order.reload
        end
        cart.cart_items.create!(product: products.last, quantity: 1)
        OrderEvent.where(order_id: orders.map(&:id), notification_recorded_at: nil)
          .update_all(notification_recorded_at: Time.current)
        orders
      end

      { shop:, orders:, seller:, buyer:, admin:, passwords: }
    end

    def create_user!(email, password, seller: false)
      User.create!(email_address: email, password:, email_verified_at: Time.current, seller:,
        service_email_notifications: false)
    end

    def create_products!(seller)
      PRODUCTS.map do |name, category_name, unit, price|
        category = ProductCategory.where("lower(name) = lower(?)", category_name).first
        category ||= ProductCategory.create!(name: category_name)
        raise "Catégorie archivée : #{category_name}." if category.archived_at?

        product = Product.create!(name:, description: "Produit fictif pour la démonstration locale.",
          product_category: category, origin: "Tarn", unit_code: unit, minimum_quantity: 1, quantity_step: 1, published: true)
        ProductPricing.replace_rules!(product:, actor: seller, values: { "base" => price })
        ProductInventory.adjust!(product:, actor: seller, quantity: "30", movement_type: "receipt", reason: "Démonstration")
        product
      end
    end

    def create_slot!(shop)
      point = FulfillmentPoint.create!(name: "Retrait à la ferme", mode: "pickup",
        location: "Adresse fictive, Albi", fee_cents: 0)
      starts_at = 5.days.from_now.change(hour: 16, min: 0, sec: 0)
      point.fulfillment_slots.create!(shop:, starts_at:, ends_at: starts_at + 2.hours,
        closes_at: starts_at - 2.hours, capacity: 30)
    end

    def ensure_delivery_slot!(shop)
      point = FulfillmentPoint.find_or_create_by!(name: "Livraison locale", mode: "delivery") do |record|
        record.location = "Zone fictive autour d'Albi"
        record.fee_cents = 250
      end
      return if point.fulfillment_slots.where(active: true).where("closes_at > ?", Time.current).exists?

      starts_at = 6.days.from_now.change(hour: 14, min: 0, sec: 0)
      point.fulfillment_slots.create!(shop:, starts_at:, ends_at: starts_at + 2.hours,
        closes_at: starts_at - 2.hours, capacity: 20)
    end

    def print_result(result)
      @output.puts "Démonstration locale prête : #{result.fetch(:shop).name}"
      if result[:passwords]
        result.fetch(:passwords).each { |email, password| @output.puts "#{email} : #{password}" }
        @output.puts "Conservez ces mots de passe : ils ne seront pas réaffichés."
      else
        @output.puts "Données déjà présentes ; mots de passe inchangés et non réaffichés."
      end
      @output.puts "Compte administrateur candidat : passkey, codes de récupération et promotion restent nécessaires."
      @output.puts "Catalogue : http://localhost:3000/catalog/products"
      @output.puts "Catégories : http://localhost:3000/catalog/categories"
      @output.puts "Boutique : http://localhost:3000/catalog/shops/#{result.fetch(:shop).id}"
      @output.puts "Commandes acheteur : http://localhost:3000/orders"
      @output.puts "Tableau vendeur : http://localhost:3000/seller"
      @output.puts "Commandes vendeur : http://localhost:3000/seller/orders"
      result.fetch(:orders).each { |order| @output.puts "Commande : http://localhost:3000/orders/#{order.id}" }
    end
end

DemoSeeds.run! unless Rails.env.test? && ENV["DEMO_SEEDS_TEST_LOAD"] == "1"
