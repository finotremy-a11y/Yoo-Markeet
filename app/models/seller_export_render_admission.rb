class SellerExportRenderAdmission < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :user
  belongs_to :session, optional: true
  belongs_to :seller_export_render_slot, optional: true

  validates :domain, inclusion: { in: %w[orders professional_customers] }
  validates :format, inclusion: { in: %w[csv pdf] }
  validates :fencing_token, presence: true
  validates :shop_context_version, numericality: { only_integer: true, greater_than: 0 }
  validate :captured_session_context

  # Only the same worker's fenced publication or certain-failure transaction releases occupancy.
  def readonly?
    persisted?
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord
  end

  private
    def captured_session_context
      unless session && session.id == captured_session_id && session.user_id == user_id && session.selected_shop_id == shop_id &&
          session.shop_context_version == shop_context_version
        errors.add(:session, :invalid)
      end
    end
end
