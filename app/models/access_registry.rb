# Loads config/access_registry.yml: one explicit access rule per application route (verb + path pattern).
class AccessRegistry
  RULES = %w[public authentication webhook internal account shared seller_access seller_owner_only seller_permission
             seller_action_permission platform_admin].freeze
  FUTURE_PERMISSIONS = (ShopStaffPermission::KEYS + %w[owner undecided]).freeze
  # Framework engines whose routes are not application decisions.
  FRAMEWORK_CONTROLLER_PREFIXES = %w[action_mailbox/ active_storage/ rails/conductor/ turbo/ view_components].freeze

  Entry = Data.define(:key, :to, :rule, :future_permission, :permission, :action_permissions, :environments) do
    def seller_access?
      rule == "seller_access"
    end

    def seller_owner_only?
      rule == "seller_owner_only"
    end

    def seller_permission?
      rule == "seller_permission"
    end

    def seller_action_permission?
      rule == "seller_action_permission"
    end

    def action_permission_for(action)
      action_permissions[action.to_s]
    end

    def applies_to?(env)
      environments.nil? || environments.include?(env.to_s)
    end
  end

  class << self
    def entries
      @entries ||= load_entries
    end

    def entry_for(request)
      pattern = request.route_uri_pattern
      return if pattern.blank?

      verb = request.head? ? "GET" : request.request_method
      entries[key(verb, pattern)]
    end

    def registrable?(route)
      FRAMEWORK_CONTROLLER_PREFIXES.none? { route.defaults[:controller].to_s.start_with?(_1) }
    end

    def key_for(route)
      key(route.verb.presence || "ANY", route.path.spec.to_s)
    end

    def target_for(route)
      controller, action = route.defaults.values_at(:controller, :action)
      controller ? "#{controller}##{action}" : "mount:#{route.app.app.class.name}"
    end

    # Differences between a route set and the registry for the given environment.
    def audit(routes, env: Rails.env)
      expected = entries.select { |_, entry| entry.applies_to?(env) }
      actual = routes.select { registrable?(_1) }.to_h { [ key_for(_1), target_for(_1) ] }
      {
        unregistered: (actual.keys - expected.keys).sort,
        stale: (expected.keys - actual.keys).sort,
        retargeted: actual.filter_map { |key, to| key if expected[key] && expected[key].to != to }.sort
      }
    end

    private
      def key(verb, pattern)
        "#{verb} #{pattern}"
      end

      def load_entries
        config = YAML.safe_load_file(Rails.root.join("config/access_registry.yml"))
        config.fetch("routes").to_h do |key, attributes|
          entry = Entry.new(key:, to: attributes.fetch("to"), rule: attributes.fetch("rule"),
            future_permission: attributes["future_permission"], permission: attributes["permission"],
            action_permissions: attributes["action_permissions"]&.transform_keys(&:to_s)&.freeze,
            environments: attributes["environments"])
          raise ArgumentError, "Unknown access rule for #{key}" unless RULES.include?(entry.rule)
          if entry.seller_permission? ? ShopStaffPermission::KEYS.exclude?(entry.permission) : entry.permission
            raise ArgumentError, "Invalid permission for #{key}"
          end
          if entry.seller_action_permission?
            unless entry.action_permissions.is_a?(Hash) && entry.action_permissions.present? &&
                entry.action_permissions.values.all? { ShopStaffPermission::KEYS.include?(_1) }
              raise ArgumentError, "Invalid action permissions for #{key}"
            end
          elsif entry.action_permissions.present?
            raise ArgumentError, "Unexpected action permissions for #{key}"
          end
          if entry.future_permission && FUTURE_PERMISSIONS.exclude?(entry.future_permission)
            raise ArgumentError, "Unknown future permission for #{key}"
          end

          [ key, entry.freeze ]
        end.freeze
      end
  end
end
