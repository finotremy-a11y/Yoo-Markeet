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
