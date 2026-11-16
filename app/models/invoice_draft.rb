# == Schema Information
#
# Table name: invoice_drafts
#
#  id                       :bigint           not null, primary key
#  abandoned_at             :datetime
#  month                    :date             not null
#  preparation_key          :string           not null
#  selection_mode           :string           default("selected"), not null
#  status                   :string           default("preparing"), not null
#  version_count            :integer          default(0), not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  professional_customer_id :bigint
#  shop_id                  :bigint           not null
#
# Indexes
#
#  index_invoice_drafts_on_id_and_shop_id               (id,shop_id) UNIQUE
#  index_invoice_drafts_on_professional_customer_id     (professional_customer_id)
#  index_invoice_drafts_on_shop_id                      (shop_id)
#  index_invoice_drafts_on_shop_id_and_month            (shop_id,month)
#  index_invoice_drafts_on_shop_id_and_preparation_key  (shop_id,preparation_key) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class InvoiceDraft < ApplicationRecord
  include AASM

  acts_as_tenant :shop
  belongs_to :professional_customer, optional: true
  has_many :invoice_draft_deliveries, dependent: :restrict_with_error
  has_many :delivery_notes, through: :invoice_draft_deliveries
  has_many :invoice_draft_versions, dependent: :restrict_with_error
  has_many :invoice_draft_events, dependent: :restrict_with_error

  validates :month, :preparation_key, presence: true
  before_update :only_allow_document_workflow
  before_destroy :prevent_changes

  aasm column: :status do
    state :preparing, initial: true
    state :generated
    state :abandoned
    event(:generate) { transitions from: %i[preparing generated], to: :generated }
    event(:abandon) { transitions from: %i[preparing generated], to: :abandoned }
  end

  def self.month_bounds(month)
    zone = Time.find_zone!("Paris")
    [ zone.local(month.year, month.month, 1), zone.local(month.next_month.year, month.next_month.month, 1) ]
  end

  private
    def apply_document_transition!(action)
      @document_workflow = true
      self.version_count += 1 if action == :generate
      self.abandoned_at = Time.current if action == :abandon
      aasm.fire!(action)
    ensure
      @document_workflow = false
    end

    def only_allow_document_workflow
      return if @document_workflow && (changes_to_save.keys - %w[status version_count abandoned_at updated_at]).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
