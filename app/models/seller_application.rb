# == Schema Information
#
# Table name: seller_applications
#
#  id         :bigint           not null, primary key
#  status     :string           default("draft"), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_seller_applications_on_user_id  (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class SellerApplication < ApplicationRecord
  include AASM

  belongs_to :user
  has_one :shop
  has_many :versions, -> { order(:version_number) }, class_name: "SellerApplicationVersion", dependent: :restrict_with_error
  has_many :events, -> { order(:occurred_at, :id) }, class_name: "SellerApplicationEvent", dependent: :restrict_with_error

  validates :status, inclusion: { in: %w[draft under_review changes_requested accepted rejected] }

  aasm column: :status do
    state :draft, initial: true
    state :under_review
    state :changes_requested
    state :accepted
    state :rejected

    event :submit do
      transitions from: :draft, to: :under_review
    end

    event :resubmit do
      transitions from: %i[changes_requested rejected], to: :under_review
    end

    event :request_more_information do
      transitions from: :under_review, to: :changes_requested
    end

    event :accept do
      transitions from: :under_review, to: :accepted
    end

    event :reject do
      transitions from: :under_review, to: :rejected
    end
  end

  def current_version
    versions.last
  end

  def editable_version
    return unless user.reload.active?

    version = current_version
    return version unless version&.submitted_at
    return unless changes_requested? || rejected?

    version.duplicate_for_revision
  end

  def submit_application!(actor:)
    with_lock do
      return false unless user.reload.active?

      version = current_version
      return false unless version&.complete_for_submission?

      previous_status = status
      version.snapshot_document_requirements!
      version.update!(submitted_at: Time.current)
      (draft? ? submit! : resubmit!)
      events.create!(
        actor: actor,
        seller_application_version: version,
        event_type: previous_status == "draft" ? "submitted" : "revision_submitted",
        from_status: previous_status,
        to_status: status,
        occurred_at: Time.current
      )
    end
    true
  end

  def request_information!(actor:, reason:)
    transition_for_review!(actor:, reason:, event_type: "information_requested") do
      request_more_information!
    end
  end

  def accept_application!(actor:)
    user.with_lock do
      with_lock do
        raise Pundit::NotAuthorizedError unless review_actor?(actor)
        return false unless user.active? && under_review? && current_version&.documents_ready?
        raise Pundit::NotAuthorizedError if user_id == actor.id

        accept!
        user.update!(seller: true)
        record_event!(actor:, event_type: "accepted", from_status: "under_review", reason: nil)
      end
    end
    true
  end

  def reject_application!(actor:, reason:)
    transition_for_review!(actor:, reason:, event_type: "rejected") do
      reject!
    end
  end

  private
    def transition_for_review!(actor:, reason:, event_type:)
      normalized_reason = reason.to_s.strip
      return false if normalized_reason.blank? || normalized_reason.length > 2000

      with_lock do
        raise Pundit::NotAuthorizedError unless review_actor?(actor)
        return false unless under_review?
        raise Pundit::NotAuthorizedError if user_id == actor.id

        previous_status = status
        yield
        record_event!(actor:, event_type:, from_status: previous_status, reason: normalized_reason)
      end
      true
    end

    def review_actor?(actor)
      actor&.platform_admin? && Current.session&.user_id == actor.id && Current.session.mfa_verified_at.present?
    end

    def record_event!(actor:, event_type:, from_status:, reason:)
      events.create!(
        actor: actor,
        seller_application_version: current_version,
        event_type: event_type,
        from_status: from_status,
        to_status: status,
        reason: reason,
        occurred_at: Time.current
      )
    end
end
