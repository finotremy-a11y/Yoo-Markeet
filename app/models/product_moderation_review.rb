# == Schema Information
#
# Table name: product_moderation_reviews
#
#  id                          :bigint           not null, primary key
#  acknowledged_at             :datetime
#  acknowledgement_due_on      :date             not null
#  closed_at                   :datetime
#  decided_at                  :datetime
#  decision_due_on             :date             not null
#  information_requested_at    :datetime
#  reference                   :string           not null
#  statement                   :text             not null
#  status                      :string           default("received"), not null
#  urgent                      :boolean          default(FALSE), not null
#  created_at                  :datetime         not null
#  updated_at                  :datetime         not null
#  product_id                  :bigint           not null
#  product_moderation_event_id :bigint           not null
#  seller_id                   :bigint           not null
#  shop_id                     :bigint           not null
#
# Indexes
#
#  idx_on_product_moderation_event_id_ce06ddea07     (product_moderation_event_id)
#  index_open_product_moderation_reviews_on_product  (product_id) UNIQUE WHERE ((status)::text <> ALL ((ARRAY['decided'::character varying, 'superseded'::character varying])::text[]))
#  index_product_moderation_reviews_on_closed_at     (closed_at)
#  index_product_moderation_reviews_on_product_id    (product_id)
#  index_product_moderation_reviews_on_reference     (reference) UNIQUE
#  index_product_moderation_reviews_on_seller_id     (seller_id)
#  index_product_moderation_reviews_on_shop_id       (shop_id)
#  index_product_moderation_reviews_queue            (shop_id,status,urgent,decision_due_on)
#
# Foreign Keys
#
#  fk_rails_...  (product_id => products.id)
#  fk_rails_...  (product_moderation_event_id => product_moderation_events.id)
#  fk_rails_...  (seller_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProductModerationReview < ApplicationRecord
  acts_as_tenant :shop
  include AASM

  DECISION_PENDING_STATUSES = %w[received in_review].freeze

  belongs_to :product
  belongs_to :product_moderation_event
  belongs_to :seller, class_name: "User"
  has_many :events, -> { order(:id) }, class_name: "ProductModerationReviewEvent", dependent: :restrict_with_error
  has_many :attachments, class_name: "ProductReviewAttachment", dependent: :restrict_with_error
  has_one :resolution, class_name: "ProductModerationResolution", dependent: :restrict_with_error

  validates :reference, presence: true, uniqueness: true
  validates :statement, presence: true, length: { maximum: 2000 }
  validates :acknowledgement_due_on, :decision_due_on, presence: true
  validate :consistent_associations

  scope :decision_overdue, ->(at: Time.current) {
    where(status: DECISION_PENDING_STATUSES).where("decision_due_on < ?", at.in_time_zone("Europe/Paris").to_date)
  }

  aasm column: :status do
    state :received, initial: true
    state :waiting_for_information, :in_review, :decided, :superseded

    event :begin_review do
      transitions from: :received, to: :in_review
    end
    event :request_information do
      transitions from: [ :received, :in_review ], to: :waiting_for_information
    end
    event :provide_information do
      transitions from: :waiting_for_information, to: :in_review
    end
    event :finish_review do
      transitions from: [ :received, :in_review ], to: :decided
    end
    event :supersede do
      transitions from: [ :received, :in_review, :waiting_for_information ], to: :superseded
    end
  end

  def acknowledgement_overdue?(at: Time.current)
    acknowledged_at.nil? && at.in_time_zone("Europe/Paris").to_date > acknowledgement_due_on
  end

  def decision_overdue?(at: Time.current)
    status.in?(DECISION_PENDING_STATUSES) && at.in_time_zone("Europe/Paris").to_date > decision_due_on
  end

  def deadline_warning_due?(at: Time.current)
    today = at.in_time_zone("Europe/Paris").to_date
    !decided? && !superseded? && !waiting_for_information? && today <= decision_due_on &&
      FrenchBusinessDays.add(today, 2) >= decision_due_on
  end

  private
    def consistent_associations
      errors.add(:product, :invalid) unless product&.shop_id == shop_id
      unless product_moderation_event&.shop_id == shop_id && product_moderation_event&.product_id == product_id &&
          product_moderation_event&.measure == "suspended"
        errors.add(:product_moderation_event, :invalid)
      end
      errors.add(:seller, :invalid) unless shop&.user_id == seller_id
    end
end
