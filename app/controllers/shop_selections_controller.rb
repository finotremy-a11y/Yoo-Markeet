class ShopSelectionsController < ApplicationController
  def show
    authorize :shop_selection, :show?, policy_class: ShopSelectionPolicy
    load_shops
  end

  def update
    authorize :shop_selection, :update?, policy_class: ShopSelectionPolicy
    selection = params.expect(shop_selection: %i[shop_id version])
    access = ShopSelection.select!(user: Current.user, session: Current.session,
      shop_id: selection[:shop_id], version: selection[:version])

    redirect_to shop_selection_path, status: :see_other,
      notice: t(access.shop.closed_at? ? "shop_selection.selected_history" : "shop_selection.selected", name: access.shop.name)
  rescue ShopSelection::InvalidSelection, ActionController::ParameterMissing
    render_selection_error(:invalid, :unprocessable_entity)
  rescue ShopSelection::StaleContext
    render_selection_error(:stale, :conflict)
  end

  private
    def load_shops
      shops = policy_scope(Shop, policy_scope_class: ShopSelectionPolicy::Scope)
      @selected_shop = shops.find_by(id: Current.session.selected_shop_id)
      @pagy, @shops = pagy(:offset, shops)
    end

    def render_selection_error(message, status)
      Current.session.reload
      load_shops
      @selection_error = t("shop_selection.errors.#{message}")
      render :show, status:
    end
end
