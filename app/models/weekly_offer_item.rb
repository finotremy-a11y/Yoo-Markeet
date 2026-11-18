# == Schema Information
#
# Table name: weekly_offer_items
#
#  id              :bigint           not null, primary key
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  product_id      :bigint           not null
#  shop_id         :bigint           not null
#  weekly_offer_id :bigint           not null
#
# Indexes
#
#  index_weekly_offer_items_on_id_and_shop_id                  (id,shop_id) UNIQUE
#  index_weekly_offer_items_on_product_id_and_shop_id          (product_id,shop_id)
#  index_weekly_offer_items_on_shop_id                         (shop_id)
#  index_weekly_offer_items_on_weekly_offer_id_and_product_id  (weekly_offer_id,product_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  ([weekly_offer_id, shop_id] => weekly_offers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class WeeklyOfferItem < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :weekly_offer
  belongs_to :product

  validates :product_id, uniqueness: { scope: :weekly_offer_id }
  validate :same_shop
  validate :draft_only
  before_destroy :prevent_published_change

  private
    def same_shop
      errors.add(:base, :invalid) unless weekly_offer&.shop_id == shop_id && product&.shop_id == shop_id
    end

    def draft_only
      errors.add(:base, :invalid) unless draft_offer?
      if persisted? && weekly_offer_id_in_database != weekly_offer_id
        errors.add(:base, :invalid)
      end
    end

    def prevent_published_change
      return if draft_offer?

      errors.add(:base, :invalid)
      throw :abort
    end

    def draft_offer?
      WeeklyOffer.where(id: weekly_offer_id, shop_id: shop_id, status: "draft").lock.first.present?
    end
end
