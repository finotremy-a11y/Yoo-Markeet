class CommunicationModerationTargetPolicy < ApplicationPolicy
  class Scope < ApplicationPolicy::Scope
    def resolve
      targets = scope.all
      return targets.none unless CommunicationModerationEventPolicy.new(user, nil).administrator?

      case targets.klass.name
      when "User" then targets.where(platform_admin: false, account_closed_at: nil)
      when "Group" then targets.where(status: %w[forming active suspended])
      when "Message" then targets.where(status: %w[published pending_scan awaiting_text_confirmation attachment_failed])
      else targets.none
      end
    end
  end
end
