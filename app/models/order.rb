# == Schema Information
#
# Table name: orders
#
#  id                                :bigint           not null, primary key
#  anonymized_at                     :datetime
#  confirmed_fulfillment             :jsonb
#  confirmed_fulfillment_at          :datetime
#  fee_cents                         :bigint           not null
#  fee_price_basis                   :string
#  fulfillment_confirmation_required :boolean          default(TRUE), not null
#  fulfillment_revision              :integer          default(0), not null
#  payment_status                    :string           default("pending"), not null
#  status                            :string           default("submitted"), not null
#  submission_key                    :string
#  subtotal_cents                    :bigint           not null
#  summary                           :jsonb            not null
#  summary_digest                    :string
#  total_cents                       :bigint           not null
#  created_at                        :datetime         not null
#  updated_at                        :datetime         not null
#  fulfillment_slot_id               :bigint
#  group_delivery_id                 :bigint
#  group_delivery_version_id         :bigint
#  group_id                          :bigint
#  professional_customer_id          :bigint
#  shop_id                           :bigint           not null
#  user_id                           :bigint
#  weekly_offer_id                   :bigint
#
# Indexes
#
#  index_orders_for_retention                 (status,id) WHERE ((anonymized_at IS NULL) AND ((status)::text = ANY ((ARRAY['delivered'::character varying, 'cancelled'::character varying])::text[])))
#  index_orders_on_fulfillment_slot_id        (fulfillment_slot_id)
#  index_orders_on_group_delivery_id          (group_delivery_id)
#  index_orders_on_group_delivery_version_id  (group_delivery_version_id)
#  index_orders_on_group_id                   (group_id)
#  index_orders_on_id_and_shop_id             (id,shop_id) UNIQUE
#  index_orders_on_professional_customer_id   (professional_customer_id)
#  index_orders_on_shop_id                    (shop_id)
#  index_orders_on_slot_status                (shop_id,fulfillment_slot_id,status)
#  index_orders_on_submission                 (shop_id,user_id,submission_key) UNIQUE
#  index_orders_on_user_id                    (user_id)
#  index_orders_on_weekly_offer_id            (weekly_offer_id)
#  index_submitted_orders_for_reminders       (created_at,id) WHERE ((status)::text = 'submitted'::text)
#  orders_group_delivery_identity             (id,shop_id,group_delivery_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...                   ([fulfillment_slot_id, shop_id] => fulfillment_slots[id, shop_id])
#  fk_rails_...                   ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...                   (shop_id => shops.id)
#  fk_rails_...                   (user_id => users.id)
#  orders_group_context           ([group_delivery_id, shop_id, group_id, weekly_offer_id] => group_deliveries[id, shop_id, group_id, weekly_offer_id])
#  orders_group_delivery_version  ([group_delivery_version_id, shop_id, group_delivery_id] => group_delivery_versions[id, shop_id, group_delivery_id])
#
class Order < ApplicationRecord
  include AASM

  TERMINAL_STATUSES = %w[refused cancelled delivered].freeze
  OCCUPYING_STATUSES = %w[submitted accepted preparing ready in_delivery delivered].freeze
  STATUSES = (OCCUPYING_STATUSES + %w[refused cancelled]).freeze

  acts_as_tenant :shop

  belongs_to :user, optional: true
  belongs_to :fulfillment_slot, optional: true
  has_many :order_items, dependent: :restrict_with_error
  has_many :order_events, dependent: :restrict_with_error
  has_many :order_cancellation_requests, dependent: :restrict_with_error
  has_many :order_price_proposals, dependent: :restrict_with_error
  has_many :order_fulfillment_proposals, dependent: :restrict_with_error
  belongs_to :professional_customer, optional: true
  belongs_to :group, optional: true
  belongs_to :weekly_offer, optional: true
  belongs_to :group_delivery, optional: true
  belongs_to :group_delivery_version, optional: true
  has_one :delivery_note, dependent: :restrict_with_error

  validates :user, :fulfillment_slot, :submission_key, :summary_digest, presence: true, unless: :anonymized_at?
  validates :summary, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :payment_status, inclusion: { in: %w[pending paid] }
  validates :fee_price_basis, inclusion: { in: %w[ht ttc] }, allow_nil: true
  validate :confirmed_fulfillment_consistent
  validate :slot_matches_shop
  validate :group_context_consistent
  before_update :only_allow_workflow_transition
  before_destroy :prevent_changes

  scope :ongoing, -> { where.not(status: TERMINAL_STATUSES) }
  scope :occupying_slot, -> { where(status: OCCUPYING_STATUSES) }

  def effective_fulfillment
    confirmed_fulfillment.presence || group_delivery_version&.fulfillment || summary.slice("point", "slot_id", "slot")
  end

  def fulfillment_mode_change_blocked?(mode)
    in_delivery? && mode != effective_fulfillment.dig("point", "mode")
  end

  aasm column: :status do
    state :submitted, initial: true
    state :accepted
    state :preparing
    state :ready
    state :in_delivery
    state :delivered
    state :refused
    state :cancelled

    event(:accept) { transitions from: :submitted, to: :accepted }
    event(:prepare) { transitions from: :accepted, to: :preparing }
    event(:mark_ready) { transitions from: :preparing, to: :ready }
    event(:dispatch) { transitions from: :preparing, to: :in_delivery }
    event(:resume_for_delivery) { transitions from: :ready, to: :preparing, guard: -> { @fulfillment_restart } }
    event(:deliver) { transitions from: %i[ready in_delivery], to: :delivered }
    event(:refuse) { transitions from: :submitted, to: :refused }
    event(:cancel) { transitions from: %i[submitted accepted preparing ready in_delivery], to: :cancelled }
  end

  private
    def group_context_consistent
      context = [ group_id, weekly_offer_id, group_delivery_id, group_delivery_version_id ]
      return if context.all?(&:nil?)

      delivery = group_delivery
      version = group_delivery_version
      unless context.none?(&:nil?) && delivery&.shop_id == shop_id &&
          delivery.group_id == group_id && delivery.weekly_offer_id == weekly_offer_id &&
          version&.group_delivery_id == delivery.id && version.shop_id == shop_id &&
          version.fulfillment_slot_id == fulfillment_slot_id
        errors.add(:group_delivery, :invalid)
      end
    end

    def apply_group_delivery_version!(version)
      @group_revision = true
      if submitted?
        update!(group_delivery_version: version, fulfillment_slot: version.fulfillment_slot,
          fulfillment_revision: fulfillment_revision + 1)
      else
        self.group_delivery_version = version
        apply_fulfillment_revision!(version.fulfillment_slot, version.fulfillment, version.final_fulfillment_at)
      end
    ensure
      @group_revision = false
    end

    def apply_fulfillment_revision!(slot, terms, time)
      @fulfillment_revision = true
      @fulfillment_restart = ready? && effective_fulfillment.dig("point", "mode") == "pickup" &&
        terms.dig("point", "mode") == "delivery"
      assign_attributes(fulfillment_slot: slot, confirmed_fulfillment: terms, confirmed_fulfillment_at: time,
        fulfillment_revision: fulfillment_revision + 1)
      if @fulfillment_restart
        aasm.fire!(:resume_for_delivery)
      else
        save!
      end
    ensure
      @fulfillment_revision = false
      @fulfillment_restart = false
    end

    def apply_workflow_transition!(event, fulfillment_at: nil, fulfillment: nil)
      @workflow_transition = event
      if event == :accept
        self.confirmed_fulfillment_at = fulfillment_at
        self.confirmed_fulfillment = fulfillment
        self.fulfillment_confirmation_required = true
      end
      aasm.fire!(event)
    ensure
      @workflow_transition = nil
    end

    def apply_payment_status!(value)
      @payment_transition = true
      update!(payment_status: value)
    ensure
      @payment_transition = false
    end

    def apply_price_revision!(summary, subtotal)
      @price_revision = true
      update!(summary: summary, subtotal_cents: subtotal, total_cents: subtotal + fee_cents)
    ensure
      @price_revision = false
    end

    def only_allow_workflow_transition
      allowed = %w[status updated_at]
      allowed += %w[confirmed_fulfillment_at confirmed_fulfillment fulfillment_confirmation_required] if @workflow_transition == :accept
      return if @workflow_transition && will_save_change_to_status? && (changes_to_save.keys - allowed).empty?
      return if @payment_transition && will_save_change_to_payment_status? &&
        (changes_to_save.keys - %w[payment_status updated_at]).empty?
      return if @price_revision && (changes_to_save.keys - %w[summary subtotal_cents total_cents updated_at]).empty?
      revision_fields = %w[fulfillment_slot_id confirmed_fulfillment confirmed_fulfillment_at fulfillment_revision updated_at]
      revision_fields << "group_delivery_version_id" if @group_revision
      revision_fields << "status" if @fulfillment_restart && status_change == %w[ready preparing]
      return if (@fulfillment_revision || @group_revision) && (changes_to_save.keys - revision_fields).empty?

      prevent_changes
    end

    def confirmed_fulfillment_consistent
      paired = confirmed_fulfillment_at.present? == confirmed_fulfillment.present?
      required = !fulfillment_confirmation_required || %w[accepted preparing ready in_delivery delivered].exclude?(status) ||
        confirmed_fulfillment_at.present?
      forbidden = %w[submitted refused].exclude?(status) || confirmed_fulfillment_at.nil?
      errors.add(:confirmed_fulfillment, :invalid) unless paired && required && forbidden
    end

    def slot_matches_shop
      return if anonymized_at? && fulfillment_slot_id.nil?

      errors.add(:fulfillment_slot, :invalid) unless fulfillment_slot && fulfillment_slot.shop_id == shop_id
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
