# == Schema Information
#
# Table name: weekly_offers
#
#  id              :bigint           not null, primary key
#  body            :text             not null
#  orders_close_at :datetime         not null
#  published_at    :datetime
#  revision        :integer          default(0), not null
#  status          :string           default("draft"), not null
#  title           :string           not null
#  week_starts_on  :date             not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  created_by_id   :bigint           not null
#  shop_id         :bigint           not null
#
# Indexes
#
#  index_weekly_offers_on_created_by_id                          (created_by_id)
#  index_weekly_offers_on_id_and_shop_id                         (id,shop_id) UNIQUE
#  index_weekly_offers_on_shop_id                                (shop_id)
#  index_weekly_offers_on_shop_id_and_status_and_week_starts_on  (shop_id,status,week_starts_on)
#
# Foreign Keys
#
#  fk_rails_...  (created_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class WeeklyOffer < ApplicationRecord
  include AASM

  acts_as_tenant :shop
  belongs_to :created_by, class_name: "User"
  has_many :weekly_offer_items, dependent: :restrict_with_error
  has_many :weekly_offer_targets, dependent: :restrict_with_error
  has_many :weekly_offer_events, dependent: :restrict_with_error

  validates :title, presence: true, length: { maximum: 200 }
  validates :body, presence: true, length: { maximum: 10_000 }
  validates :week_starts_on, :orders_close_at, presence: true
  validates :revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :status, inclusion: { in: %w[draft published closed] }
  validate :publication_consistent
  validate :starts_as_draft, on: :create
  validate :published_content_immutable, on: :update
  before_destroy :prevent_published_destruction

  aasm column: :status do
    state :draft, initial: true
    state :published
    state :closed
    event(:publish) { transitions from: :draft, to: :published }
    event(:close) { transitions from: :published, to: :closed }
  end

  private
    def publication_consistent
      errors.add(:published_at, :invalid) if (status == "draft") != published_at.nil?
    end

    def starts_as_draft
      errors.add(:status, :invalid) unless draft?
    end

    def published_content_immutable
      return if status_in_database == "draft"

      allowed = status_in_database == "published" && status == "closed" ? %w[status updated_at] : %w[updated_at]
      errors.add(:base, :invalid) if (changes_to_save.keys - allowed).any?
    end

    def prevent_published_destruction
      return if draft?

      errors.add(:base, :invalid)
      throw :abort
    end
end
