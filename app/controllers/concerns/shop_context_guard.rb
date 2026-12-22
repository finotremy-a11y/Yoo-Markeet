module ShopContextGuard
  private
    def with_shop_context_guard
      return yield unless Current.session

      session_id = Current.session.id
      user_id = Current.user.id
      ShopSelection.with_context_lock(session_id) do
        current_session = Session.includes(:user).find_by(id: session_id, user_id:)
        raise Pundit::NotAuthorizedError unless current_session&.resume!(track_activity: track_session_activity?)

        Current.session = current_session
        if !request.get? && !request.head? && current_session.shop_context_version >= 2 &&
            params[:shop_context_version].to_s != current_session.shop_context_version.to_s
          raise ShopSelection::StaleContext
        end
        snapshot = [ current_session.id, current_session.selected_shop_id, current_session.shop_context_version ].freeze
        Current.set(shop_context_snapshot: snapshot) { yield }
      end
    end

    def with_shop_read_context
      shop_context_present? ? with_shop_context_guard { yield } : yield
    end
end
