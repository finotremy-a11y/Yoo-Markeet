class CommunicationTarget < ApplicationRecord
  belongs_to :communication
  belongs_to :group, optional: true
  belongs_to :user, optional: true

  validate :target_matches_communication
  before_update :prevent_changes
  before_destroy :prevent_confirmed_changes

  private
    def target_matches_communication
      valid = case communication&.target_kind
      when "groups"
        ActsAsTenant.with_tenant(communication.shop) do
          group && user_id.nil? && shop_id == communication.shop_id && group.shop_id == communication.shop_id
        end
      when *Communication::PLATFORM_TARGET_KINDS
        user && group_id.nil? && shop_id.nil? && user.active? && user.email_verified?
      else
        false
      end
      errors.add(:base, :invalid) unless valid
    end

    def prevent_confirmed_changes
      return if communication&.draft?

      errors.add(:base, :invalid)
      throw :abort
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
