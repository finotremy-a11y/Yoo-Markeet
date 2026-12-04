class SellerProfessionalCustomerExport < ApplicationRecord
  include PrivateExportFile

  acts_as_tenant :shop

  belongs_to :user
  belongs_to :session, optional: true
  has_one_attached :file
  has_many :items, class_name: "SellerProfessionalCustomerExportItem", dependent: :delete_all,
    inverse_of: :seller_professional_customer_export

  validates :expires_at, presence: true
  validates :shop_context_version, :source_count,
    numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :session_belongs_to_user

  scope :expired_or_invalidated, ->(at = Time.current) {
    where(expires_at: ..at).or(where.not(invalidated_at: nil))
  }

  private
    def session_belongs_to_user
      errors.add(:session, :invalid) if session && session.user_id != user_id
    end
end
