module Seller
  class StaffMembersController < BaseController
    around_action :with_shop_tenant

    def index
      @pagy, @memberships = pagy(:offset,
        policy_scope(ShopStaffMembership).active.includes(:user, :permissions).order(:id))
      @invitations_pagy, @invitations = pagy(:offset,
        policy_scope(ShopStaffInvitation).pending.where("expires_at > ?", Time.current).order(:created_at, :id),
        page_key: "invitations_page")
      @invitation = ShopStaffInvitation.new(shop: @shop)
    end

    def edit
      authorize membership
    end

    def update
      authorize membership
      ShopStaffWorkflow.new(actor: Current.user, shop: @shop).update_permissions!(membership.id, permission_params)
      redirect_to seller_staff_members_path, notice: t("shop_staff.permissions_updated")
    rescue ShopStaffWorkflow::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to seller_staff_members_path, alert: t("shop_staff.action_unavailable")
    end

    def destroy
      authorize membership
      ShopStaffWorkflow.new(actor: Current.user, shop: @shop).revoke!(membership.id)
      redirect_to seller_staff_members_path, notice: t("shop_staff.member_revoked")
    rescue ShopStaffWorkflow::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to seller_staff_members_path, alert: t("shop_staff.action_unavailable")
    end

    private
      def with_shop_tenant(&block)
        @shop = Current.shop_access.shop
        ActsAsTenant.with_tenant(@shop, &block)
      end

      def membership
        @membership ||= policy_scope(ShopStaffMembership).active.find(params[:id])
      end

      def permission_params
        params.fetch(:shop_staff_membership, {}).permit(permissions: []).fetch(:permissions, [])
      end
  end
end
