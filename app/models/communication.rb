# == Schema Information
#
# Table name: communications
#
#  id                          :bigint           not null, primary key
#  body                        :text             not null
#  category                    :string           not null
#  confirmed_at                :datetime
#  confirmed_recipients_digest :string(64)
#  confirmed_revision          :integer
#  idempotency_key             :string           not null
#  revision                    :integer          default(1), not null
#  scope_kind                  :string           not null
#  status                      :string           default("draft"), not null
#  subject                     :string           not null
#  target_kind                 :string           not null
#  created_at                  :datetime         not null
#  updated_at                  :datetime         not null
#  author_id                   :bigint           not null
#  shop_id                     :bigint
#  target_shop_id              :bigint
#  weekly_offer_id             :bigint
#
# Indexes
#
#  idx_on_author_id_status_created_at_id_986a4cad4c       (author_id,status,created_at,id)
#  index_communications_on_author_and_idempotency_key     (author_id,idempotency_key) UNIQUE
#  index_communications_on_author_id                      (author_id)
#  index_communications_on_id_and_shop_id                 (id,shop_id) UNIQUE
#  index_communications_on_shop_id                        (shop_id)
#  index_communications_on_shop_id_and_created_at_and_id  (shop_id,created_at,id)
#  index_communications_on_target_shop_id                 (target_shop_id)
#  index_communications_on_weekly_offer_id                (weekly_offer_id)
#
# Foreign Keys
#
#  fk_rails_...  ([weekly_offer_id, shop_id] => weekly_offers[id, shop_id])
#  fk_rails_...  (author_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (target_shop_id => shops.id)
#  fk_rails_...  (weekly_offer_id => weekly_offers.id)
#
class Communication < ApplicationRecord
  belongs_to :shop, optional: true
  belongs_to :target_shop, class_name: "Shop", optional: true
  belongs_to :author, class_name: "User"
  belongs_to :weekly_offer, optional: true
  has_many :communication_targets, dependent: :destroy
  has_many :communication_recipients, dependent: :restrict_with_error
  has_many :communication_recipient_groups, through: :communication_recipients

  CATEGORIES = %w[group_announcements shop_news promotions].freeze
  PLATFORM_FILTER_TARGET_KINDS = %w[
    platform_shop_responsibles platform_sellers platform_customers platform_shop_accounts platform_all_users
  ].freeze
  PLATFORM_TARGET_KINDS = ([ "platform_users" ] + PLATFORM_FILTER_TARGET_KINDS).freeze
  TARGET_KINDS = (%w[groups shop_followers] + PLATFORM_TARGET_KINDS).freeze
  STATUSES = %w[draft confirmed].freeze

  validates :scope_kind, inclusion: { in: %w[shop platform] }
  validates :category, inclusion: { in: CATEGORIES }
  validates :target_kind, inclusion: { in: TARGET_KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :subject, presence: true, length: { maximum: 200 }
  validates :body, presence: true, length: { maximum: 10_000 }
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validate :scope_and_targets_match
  validate :source_offer_matches
  before_update :prevent_confirmed_changes
  before_destroy :prevent_confirmed_destruction

  def draft?
    status == "draft"
  end

  def confirmed?
    status == "confirmed"
  end

  def target_ids
    communication_targets.order(:id).map { |target| target.group_id || target.user_id }
  end

  private
    def scope_and_targets_match
      valid = case scope_kind
      when "shop"
        target_kind.in?(%w[groups shop_followers]) &&
          shop_id.present? && target_shop_id.nil?
      when "platform"
        target_kind.in?(PLATFORM_TARGET_KINDS) &&
          shop_id.nil? && ((target_kind == "platform_shop_accounts") == target_shop_id.present?)
      else
        false
      end
      errors.add(:base, :invalid) unless valid
      errors.add(:shop, :invalid) if shop_id.present? && shop&.closed_at.present?
      errors.add(:target_shop, :invalid) if target_shop_id.present? && target_shop&.closed_at.present?
      errors.add(:category, :invalid) unless category_matches_target?
    end

    def category_matches_target?
      case target_kind
      when "groups" then category.in?(%w[group_announcements promotions])
      when "shop_followers", *PLATFORM_TARGET_KINDS then category.in?(%w[shop_news promotions])
      else false
      end
    end

    def source_offer_matches
      return if weekly_offer_id.nil?

      valid = shop && ActsAsTenant.with_tenant(shop) do
        scope_kind == "shop" && target_kind == "groups" && category == "promotions" &&
          weekly_offer&.shop_id == shop_id && weekly_offer.published?
      end
      errors.add(:weekly_offer, :invalid) unless valid
    end

    def prevent_confirmed_changes
        if status_in_database == "draft"
          if draft?
            allowed = %w[category target_kind target_shop_id subject body revision updated_at]
            return if (changes_to_save.keys - allowed).empty?
          elsif confirmed?
            allowed = %w[status confirmed_at confirmed_revision confirmed_recipients_digest updated_at]
            return if (changes_to_save.keys - allowed).empty? && confirmed_revision == revision
          end
        end

      errors.add(:base, :invalid)
      throw :abort
    end

    def prevent_confirmed_destruction
      return if draft?

      errors.add(:base, :invalid)
      throw :abort
    end
end
