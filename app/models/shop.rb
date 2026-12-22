# == Schema Information
#
# Table name: shops
#
#  id                    :bigint           not null, primary key
#  address_line_1        :string
#  address_line_2        :string
#  city                  :string
#  closed_at             :datetime
#  contact_email         :string
#  contact_phone         :string
#  description           :text
#  name                  :string           not null
#  postal_code           :string
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  municipality_id       :bigint
#  seller_application_id :bigint           not null
#  user_id               :bigint           not null
#
# Indexes
#
#  index_shops_on_closed_at              (closed_at)
#  index_shops_on_municipality_id        (municipality_id)
#  index_shops_on_seller_application_id  (seller_application_id) UNIQUE
#  index_shops_on_user_id                (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (municipality_id => municipalities.id)
#  fk_rails_...  (seller_application_id => seller_applications.id)
#  fk_rails_...  (user_id => users.id)
#
class Shop < ApplicationRecord
  belongs_to :user
  belongs_to :seller_application
  belongs_to :municipality, optional: true
  has_many :products, dependent: :restrict_with_error
  has_many :shop_media, class_name: "ShopMedia", dependent: :restrict_with_error
  has_many :groups, dependent: :restrict_with_error

  validates :name, presence: true, length: { maximum: 200 }
  validates :description, length: { maximum: 10_000 }
  validates :contact_email, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true
  validates :contact_phone, length: { maximum: 50 }
  validates :address_line_1, :address_line_2, :city, length: { maximum: 200 }
  validates :postal_code, length: { maximum: 20 }
  validate :application_belongs_to_seller, on: :create
  before_validation :assign_municipality, if: -> { will_save_change_to_city? || will_save_change_to_postal_code? }
  after_update_commit :project_billing_incidents_to_new_owner, if: :saved_change_to_user_id?

  def update_municipality!
    assign_municipality
    update_columns(municipality_id: municipality_id)
  end

  def close!(actor:, password:)
    actor.with_lock do
      return :not_allowed unless actor.id == user_id && actor.active? && actor.seller?
      return :invalid_password unless actor.authenticate(password)

      seller_application.with_lock do
        with_lock do
          return :not_allowed if closed_at? || !seller_application.accepted?
          pending_orders = ActsAsTenant.with_tenant(self) do
            Order.ongoing.exists?
          end
          return :orders_pending if pending_orders

          pending_reviews = ActsAsTenant.with_tenant(self) do
            ProductModerationReview.where.not(status: %w[decided superseded]).exists?
          end
          return :review_pending if pending_reviews

          update!(closed_at: Time.current)
          ActsAsTenant.with_tenant(self) { ProductModerationEvent.where(closed_at: nil).update_all(closed_at: closed_at) }
          actor.update!(seller: false)
          seller_application.events.create!(
            actor: actor, event_type: "shop_closed", from_status: "accepted", to_status: "accepted", occurred_at: closed_at
          )
        end
      end
    end
    :closed
  end

  private
    def project_billing_incidents_to_new_owner
      return unless BillingFeature.enabled? && ENV["BILLING_ISOLATED_TEST"] == "1"

      BillingIncidentOwnerProjectionJob.perform_later(id)
    end

    def assign_municipality
      candidates = city.present? && postal_code.present? ? Municipality.matching(city: city, postal_code: postal_code).limit(2).to_a : []
      self.municipality = candidates.one? ? candidates.first : nil
    end

    def application_belongs_to_seller
      unless user&.active? && user.seller? && seller_application&.accepted? && seller_application.user_id == user_id
        errors.add(:seller_application, :invalid)
      end
    end
end
