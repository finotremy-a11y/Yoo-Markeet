# Resolves the seller context on every request of the seller namespace (bloc 13).
# The route must carry an explicit AccessRegistry decision; rights are rebuilt from the database each time.
module SellerContext
  extend ActiveSupport::Concern

  included do
    before_action :resolve_seller_context
    around_action :with_locked_shop_context
  end

  private
    def resolve_seller_context
      @seller_route = AccessRegistry.entry_for(request)
      unless (@seller_route&.seller_access? || @seller_route&.seller_owner_only? ||
          @seller_route&.seller_permission? || @seller_route&.seller_action_permission?) &&
          @seller_route.to == "#{controller_path}##{action_name}"
        raise Pundit::NotAuthorizedError, "Seller route without an access decision"
      end

      Current.shop_access = ShopAccess.resolve(user: Current.user)
      if Current.shop_access.nil? && (Current.session.selected_shop_id.present? || Current.session.shop_context_version.positive? ||
          ShopAccess.available(user: Current.user).limit(2).count > 1)
        ShopSelection.clear_invalid!(user: Current.user, session: Current.session) if Current.session.selected_shop_id.present?
        redirect_to shop_selection_path, alert: t("shop_selection.errors.invalid")
        return
      end
      # Collaborator access is explicit per route, or per submitted action for mixed workflow endpoints.
      # An absent/unknown action remains reserved to the owner.
      raise ActiveRecord::RecordNotFound unless seller_route_allowed?(Current.shop_access)
    end

    def with_locked_shop_context
      with_shop_context_guard do
        Current.shop_access = ShopAccess.resolve(user: Current.user)
        raise ActiveRecord::RecordNotFound unless seller_route_allowed?(Current.shop_access)

        yield
      end
    end

    def seller_route_allowed?(access)
      return false unless access

      return true if access.owner?
      return false unless access.staff?
      return true if @seller_route.seller_access?

      if @seller_route.seller_permission?
        access.allows?(@seller_route.permission)
      elsif @seller_route.seller_action_permission?
        submitted_action = params[:order_event][:action] if params[:order_event].is_a?(ActionController::Parameters)
        permission = @seller_route.action_permission_for(submitted_action)
        permission.present? && access.allows?(permission)
      else
        false
      end
    end

    # Locks the active shop, then rebuilds the access from the database. ShopStaffWorkflow locks the shop
    # before changing memberships or permissions, so a revocation committed before this lock is refused
    # and a later one waits for the end of the request.
    def with_locked_seller_shop(&block)
      shop = Current.shop_access.shop
      User.transaction do
        ShopSelection.lock_current_context!(user: Current.user)
        shop.lock!
        access = ShopAccess.for(user: Current.user, shop:)
        raise ActiveRecord::RecordNotFound unless seller_route_allowed?(access)

        authorize shop, :update? if access.owner?
        Current.shop_access = access
        @shop = shop
        ActsAsTenant.with_tenant(shop, &block)
      end
    end
end
