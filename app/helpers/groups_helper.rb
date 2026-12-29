module GroupsHelper
  def group_event_author_category(event)
    category = if event.actor_id.present?
      case event.event_type
      when "created", "created_from_request", "administrator_suspended", "delivery_confirmed"
        "shop"
      when "group_updated"
        case event.event_data["place_chosen_by_administrator"]
        when true then "administrator"
        when false then "shop"
        end
      end
    end

    t("groups.history_authors.#{category || 'unavailable'}")
  end
end
