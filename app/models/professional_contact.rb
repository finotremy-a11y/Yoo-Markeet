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
