class GroupRequestsController < ApplicationController
  around_action :without_tenant

  def index
    @pagy, @requests = pagy(:offset, policy_scope(GroupRequest).includes(:shop, :group).order(created_at: :desc, id: :desc))
  end

  rate_limit to: 5, within: 1.hour, only: :create, with: -> { redirect_to new_group_request_path, alert: t("flash.rate_limited") }

  def new
    @request = GroupRequest.new
    @shops_pagy, @shops = pagy(:offset, Shop.where(closed_at: nil).order(:name, :id), page_key: "shops_page")
    authorize @request
  end

  def create
    authorize GroupRequest.new
    shop = Shop.where(closed_at: nil).find(params.require(:group_request).fetch(:shop_id))
    @request = GroupWorkflow.request!(
      actor: Current.user, shop:,
      attributes: request_params.except(:shop_id)
    )
    redirect_to group_requests_path, notice: t("groups.request_sent")
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound
    @request ||= GroupRequest.new(request_params.except(:shop_id))
    @shops_pagy, @shops = pagy(:offset, Shop.where(closed_at: nil).order(:name, :id), page_key: "shops_page")
    render :new, status: :unprocessable_entity
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def request_params
      params.require(:group_request).permit(:shop_id, :group_name, :representative_name, :representative_role)
    end
end
