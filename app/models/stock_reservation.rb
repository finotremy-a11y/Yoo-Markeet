# == Schema Information
#
# Table name: stock_reservations
#
#  id                   :bigint           not null, primary key
#  idempotency_key      :string           not null
#  quantity             :decimal(12, 3)   not null
#  status               :string           default("reserved"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  actor_id             :bigint
#  product_id           :bigint           not null
#  product_inventory_id :bigint           not null
#  shop_id              :bigint           not null
#
# Indexes
#
#  index_stock_reservations_on_actor_id              (actor_id)
#  index_stock_reservations_on_id_and_shop_id        (id,shop_id) UNIQUE
#  index_stock_reservations_on_id_shop_product       (id,shop_id,product_id) UNIQUE
#  index_stock_reservations_on_inventory_and_key     (product_inventory_id,idempotency_key) UNIQUE
#  index_stock_reservations_on_product_id            (product_id)
#  index_stock_reservations_on_product_inventory_id  (product_inventory_id)
#  index_stock_reservations_on_shop_id               (shop_id)
#  index_stock_reservations_on_shop_product_status   (shop_id,product_id,status)
#
# Foreign Keys
#
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  ([product_inventory_id, shop_id, product_id] => product_inventories[id, shop_id, product_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class StockReservation < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product
  belongs_to :product_inventory
  belongs_to :actor, class_name: "User"
  has_many :stock_movements, dependent: :restrict_with_error
  has_one :order_item, dependent: :restrict_with_error

  STATUSES = %w[reserved allocated released fulfilled].freeze

  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validates :quantity, numericality: { greater_than: 0 }
  validates :status, inclusion: { in: STATUSES }
  validate :inventory_and_product_match
  before_update :only_allow_service_transition
  before_destroy :prevent_changes

  def self.reserve!(product:, quantity:, idempotency_key:, actor:)
    key = idempotency_key.to_s
    raise ArgumentError, "An idempotency key is required" if key.blank? || key.length > 128

    ProductInventory.transaction(requires_new: true) do
      authorized_actor!(product, actor)
      product.lock!
      raise ArgumentError, "Product is not available for ordering" unless product.sellable?
      amount = ExactQuantity.parse(quantity, fractional: UnitOfMeasure.fractional?(product.unit_code))
      raise ArgumentError, "Quantity does not meet the product rules" unless product.order_quantity_valid?(amount)

      inventory = ProductInventory.create_or_find_by!(shop_id: product.shop_id, product_id: product.id)
      inventory.with_lock do
        existing = inventory.stock_reservations.find_by(idempotency_key: key)
        if existing
          unless existing.quantity == amount && existing.actor_id == actor.id && !existing.order_item
            raise ArgumentError, "Idempotency key reused for a different operation"
          end

          next existing
        end

        available = inventory.on_hand_quantity - inventory.reserved_quantity - inventory.allocated_quantity
        raise ActiveRecord::RecordInvalid, inventory if available < amount

        inventory.update!(reserved_quantity: inventory.reserved_quantity + amount)
        reservation = inventory.stock_reservations.create!(
          shop: inventory.shop, product: product, actor: actor,
          idempotency_key: key, quantity: amount, status: "reserved"
        )
        inventory.stock_movements.create!(
          shop: inventory.shop, product: product, stock_reservation: reservation,
          actor: actor, movement_type: "reservation", quantity: amount,
          on_hand_delta: 0, reason: "Stock reserved"
        )
        reservation
      end
    end
  end

  def transition!(to:, actor:)
    raise ArgumentError, "Invalid reservation state" unless STATUSES.include?(to)

    ProductInventory.transaction(requires_new: true) do
      self.class.authorized_actor!(product, actor)
      product_inventory.with_lock do
        lock!
        raise Pundit::NotAuthorizedError if order_item
        apply_transition!(to, actor)
      end
    end
  end

  def self.authorized_actor!(product, actor)
    raise Pundit::NotAuthorizedError unless actor&.id && Current.session&.user_id == actor.id &&
      ActsAsTenant.current_tenant&.id == product.shop_id

    seller = User.lock.find_by(id: actor.id)
    session = Session.lock.find_by(id: Current.session.id, user_id: actor.id)
    shop = Shop.lock.find_by(id: product.shop_id)
    now = Time.current
    expired = !session || if seller&.platform_admin?
      session.created_at <= now - Session::ADMIN_MAX_AGE ||
        (session.last_activity_at || session.created_at) <= now - Session::ADMIN_IDLE_TIMEOUT ||
        session.mfa_verified_at.nil?
                          else
      session.created_at <= now - Session::ORDINARY_MAX_AGE
                          end
    raise Pundit::NotAuthorizedError unless seller&.active? && seller.seller? &&
      shop&.user_id == seller.id && shop.closed_at.nil? && !expired
  end

  private
    def apply_transition!(to, actor)
      raise ArgumentError, "Only active reservations can change" unless %w[reserved allocated].include?(status)
      if to == "allocated" && status == "reserved"
        product_inventory.update!(
          reserved_quantity: product_inventory.reserved_quantity - quantity,
          allocated_quantity: product_inventory.allocated_quantity + quantity
        )
        movement_type = "allocation"
      elsif to == "released"
        attribute = status == "reserved" ? :reserved_quantity : :allocated_quantity
        product_inventory.update!(attribute => product_inventory.public_send(attribute) - quantity)
        movement_type = "release"
      elsif to == "fulfilled"
        raise ActiveRecord::RecordInvalid, product_inventory if product_inventory.on_hand_quantity < quantity

        attribute = status == "reserved" ? :reserved_quantity : :allocated_quantity
        product_inventory.update!(
          attribute => product_inventory.public_send(attribute) - quantity,
          on_hand_quantity: product_inventory.on_hand_quantity - quantity
        )
        movement_type = "fulfillment"
      else
        raise ArgumentError, "Invalid reservation transition"
      end

      @transitioning = true
      begin
        update!(status: to)
      ensure
        @transitioning = false
      end
      product_inventory.stock_movements.create!(
        shop: shop, product: product, stock_reservation: self, actor: actor,
        movement_type: movement_type, quantity: quantity,
        on_hand_delta: to == "fulfilled" ? -quantity : 0,
        reason: "Reservation #{to}"
      )
    end

    def inventory_and_product_match
      errors.add(:product_inventory, :invalid) unless product_inventory &&
        product_inventory.shop_id == shop_id && product_inventory.product_id == product_id
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end

    def only_allow_service_transition
      changes = changes_to_save.keys
      return if @transitioning && changes.include?("status") && (changes - %w[status updated_at]).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
