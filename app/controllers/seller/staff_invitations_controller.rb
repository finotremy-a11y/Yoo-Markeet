module Seller
  class StaffInvitationsController < BaseController
    around_action :with_shop_tenant
    rate_limit to: 20, within: 1.hour, only: :create,
      with: -> { redirect_to seller_staff_members_path, alert: t("flash.rate_limited") }

    def create
      authorize ShopStaffInvitation.new(shop: @shop)
      ShopStaffWorkflow.new(actor: Current.user, shop: @shop)
        .invite!(email: invitation_params[:recipient_email], permissions: invitation_params.fetch(:permissions, []))
      redirect_to seller_staff_members_path, notice: t("shop_staff.invitation_sent")
    rescue ShopStaffWorkflow::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to seller_staff_members_path, alert: t("shop_staff.action_unavailable")
    end

    def destroy
      invitation = policy_scope(ShopStaffInvitation).find(params[:id])
      authorize invitation
      ShopStaffWorkflow.new(actor: Current.user, shop: @shop).revoke_invitation!(invitation.id)
      redirect_to seller_staff_members_path, notice: t("shop_staff.invitation_revoked")
    rescue ShopStaffWorkflow::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to seller_staff_members_path, alert: t("shop_staff.action_unavailable")
    end

    private
      def with_shop_tenant(&block)
        @shop = Current.shop_access.shop
        ActsAsTenant.with_tenant(@shop, &block)
      end

      def invitation_params
        @invitation_params ||= params.require(:shop_staff_invitation).permit(:recipient_email, permissions: [])
      end
  end
end
