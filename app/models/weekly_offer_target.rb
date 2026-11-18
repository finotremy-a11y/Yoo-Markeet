# == Schema Information
#
# Table name: weekly_offer_targets
#
#  id              :bigint           not null, primary key
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  group_id        :bigint           not null
#  shop_id         :bigint           not null
#  weekly_offer_id :bigint           not null
#
# Indexes
#
#  idx_on_group_id_shop_id_weekly_offer_id_90103fc487          (group_id,shop_id,weekly_offer_id)
#  index_weekly_offer_targets_on_id_and_shop_id                (id,shop_id) UNIQUE
#  index_weekly_offer_targets_on_offer_group_shop              (weekly_offer_id,group_id,shop_id) UNIQUE
#  index_weekly_offer_targets_on_shop_id                       (shop_id)
#  index_weekly_offer_targets_on_weekly_offer_id_and_group_id  (weekly_offer_id,group_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  ([weekly_offer_id, shop_id] => weekly_offers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class WeeklyOfferTarget < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :weekly_offer
  belongs_to :group

  validates :group_id, uniqueness: { scope: :weekly_offer_id }
  validate :same_shop
  validate :draft_only
  before_destroy :prevent_published_change

  private
    def same_shop
      errors.add(:base, :invalid) unless weekly_offer&.shop_id == shop_id && group&.shop_id == shop_id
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
