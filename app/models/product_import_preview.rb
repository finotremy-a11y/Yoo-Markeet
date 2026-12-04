# Temporary storage only: callers supply the token digest, serialized payload and deadlines.
# Confirmation must atomically clear payload and set receipt_expires_at and both counts.
# Page visitation semantics and authorization belong to the future import workflow.
# Session deletion invalidates both states through the database foreign key.
# == Schema Information
#
# Table name: product_import_previews
#
#  id                 :bigint           not null, primary key
#  created_count      :integer
#  expires_at         :datetime         not null
#  page_count         :integer          not null
#  payload            :text
#  receipt_expires_at :datetime
#  state              :string           default("pending"), not null
#  token_digest       :string           not null
#  updated_count      :integer
#  visited_pages      :integer          default(0), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  session_id         :bigint           not null
#  shop_id            :bigint           not null
#  user_id            :bigint           not null
#
# Indexes
#
#  index_product_import_previews_on_session_id       (session_id)
#  index_product_import_previews_on_shop_id          (shop_id)
#  index_product_import_previews_on_token_digest     (token_digest) UNIQUE
#  index_product_import_previews_on_user_id          (user_id)
#  index_product_import_previews_pending_expiration  (expires_at) WHERE ((state)::text = 'pending'::text)
#  index_product_import_previews_receipt_expiration  (receipt_expires_at) WHERE ((state)::text = 'confirmed'::text)
#
# Foreign Keys
#
#  fk_rails_...  (session_id => sessions.id) ON DELETE => cascade
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
class ProductImportPreview < ApplicationRecord
  include AASM

  acts_as_tenant :shop
  belongs_to :user
  belongs_to :session

  encrypts :payload

  validates :token_digest, :expires_at, presence: true
  validates :token_digest, uniqueness: true
  validates :state, inclusion: { in: %w[pending confirmed] }
  validates :visited_pages, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :page_count, numericality: { only_integer: true, greater_than: 0 }
  validates :created_count, :updated_count,
    numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validate :state_fields_are_consistent
  validate :session_belongs_to_user

  aasm column: :state do
    state :pending, initial: true
    state :confirmed
  end

  scope :expired, ->(at = Time.current) {
    where(state: "pending", expires_at: ..at)
      .or(where(state: "confirmed", receipt_expires_at: ..at))
  }

  def expired?(at: Time.current)
    deadline = confirmed? ? receipt_expires_at : expires_at
    deadline.nil? || deadline <= at
  end

  private
    def state_fields_are_consistent
      if pending?
        errors.add(:payload, :blank) if payload.nil?
        %i[receipt_expires_at created_count updated_count].each do |attribute|
          errors.add(attribute, :invalid) unless public_send(attribute).nil?
        end
      elsif confirmed?
        errors.add(:payload, :invalid) unless payload.nil?
        %i[receipt_expires_at created_count updated_count].each do |attribute|
          errors.add(attribute, :blank) if public_send(attribute).nil?
        end
      end
    end

    def session_belongs_to_user
      errors.add(:session, :invalid) if session && session.user_id != user_id
    end
end
