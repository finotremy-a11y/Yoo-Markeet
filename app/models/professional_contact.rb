# == Schema Information
#
# Table name: professional_contacts
#
#  id                       :bigint           not null, primary key
#  archived_at              :datetime
#  email_address            :string           not null
#  functions                :string           default([]), not null, is an Array
#  name                     :string           not null
#  phone                    :string
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  professional_customer_id :bigint           not null
#  shop_id                  :bigint           not null
#
# Indexes
#
#  idx_on_professional_customer_id_archived_at_1fb02218cb   (professional_customer_id,archived_at)
#  index_professional_contacts_identity                     (id,shop_id,professional_customer_id) UNIQUE
#  index_professional_contacts_on_professional_customer_id  (professional_customer_id)
#  index_professional_contacts_on_shop_id                   (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class ProfessionalContact < ApplicationRecord
  include ProfessionalRecord

  FUNCTIONS = %w[ordering delivery accounting billing].freeze
  scope :available, -> { where(archived_at: nil) }
  normalizes :email_address, with: ->(value) { value&.strip&.downcase }

  validates :name, presence: true, length: { maximum: 200 }
  validates :email_address, presence: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :phone, length: { maximum: 50 }
  validate :known_functions

  def recipient_snapshot
    attributes.slice("id", "name", "email_address", "phone", "functions")
  end

  private
    def known_functions
      errors.add(:functions, :invalid) unless functions.present? && (functions - FUNCTIONS).empty?
    end
end
