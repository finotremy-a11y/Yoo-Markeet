class GroupDeliveriesController < ApplicationController
  around_action :without_tenant
  before_action :require_verified_email, only: :create
  rate_limit to: 20, within: 3.minutes, only: :create, with: -> { redirect_to groups_path, alert: t("flash.rate_limited") }

  def index
    access = ShopAccess.resolve(user: Current.user)
    if access&.staff? && access.allows?("deliveries")
      @group = load_staff_group(access)
      authorize GroupDelivery.new(shop: @group.shop, group: @group), :index?, policy_class: GroupDeliveryPolicy
    else
      @group = policy_scope(Group).find(params[:group_id])
      authorize @group, :show?
    end
    ActsAsTenant.with_tenant(@group.shop) do
      @pagy, @deliveries = pagy(:offset,
        policy_scope(GroupDelivery).where(group_id: @group.id).includes(:weekly_offer, :current_version).order(id: :desc))
    end
  end

  def new
    load_group
    @delivery = GroupDelivery.new(shop: @group.shop, group: @group)
    authorize @delivery, :create?
    load_options
  end

  def create
    load_group
    authorize GroupDelivery.new(shop: @group.shop, group: @group), :create?
    values = params.require(:group_delivery).permit(:weekly_offer_id, :slot_id, :final_at)
    @delivery = ActsAsTenant.with_tenant(@group.shop) do
      GroupDeliveryWorkflow.create!(actor: Current.user, group: @group,
        weekly_offer_id: values[:weekly_offer_id], slot_id: values[:slot_id], final_at: final_time(values[:final_at]))
    end
    redirect_to group_delivery_path(@delivery), notice: t("group_deliveries.created")
  rescue GroupDeliveryWorkflow::Changed
    redirect_to new_group_delivery_path(group_id: @group.id), alert: t("group_deliveries.changed")
  rescue GroupDeliveryWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to new_group_delivery_path(group_id: @group.id), alert: t("group_deliveries.unavailable")
  end

  def show
    @delivery = policy_scope(GroupDelivery).includes(:shop, :group, :weekly_offer, :current_version).find(params[:id])
    authorize @delivery
    response.headers["Cache-Control"] = "no-store"
    ActsAsTenant.with_tenant(@delivery.shop) do
      @versions_pagy, @versions = pagy(:offset, @delivery.group_delivery_versions.order(number: :desc), page_key: "versions_page")
      if policy(@delivery).withdraw?
        @pending_proposal = @delivery.group_delivery_proposals.find_by(status: "pending")
        @proposals_pagy, @proposals = pagy(:offset, @delivery.group_delivery_proposals.order(id: :desc), page_key: "proposals_page")
        if @delivery.shop.user_id == Current.user.id
          orders = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope).where(group_delivery_id: @delivery.id)
          @orders_pagy, @orders = pagy(:offset, orders.order(id: :desc), page_key: "orders_page")
        end
        @slots_pagy, @slots = pagy(:offset,
          matching_slots(@delivery.group, current_slot_id: @delivery.current_version&.fulfillment_slot_id), page_key: "slots_page")
        @proposal_key = SecureRandom.uuid
      end
    end
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def load_group
      access = ShopAccess.resolve(user: Current.user)
      if access&.staff? && access.allows?("deliveries")
        @group = load_staff_group(access)
      else
        @group = policy_scope(Group).includes(:shop, :fulfillment_point).find(params[:group_id])
      end
    end

    def load_staff_group(access)
      ActsAsTenant.without_tenant do
        Group.includes(:shop, :fulfillment_point).where(shop_id: access.shop.id).find(params[:group_id])
      end
    end

    def load_options
      ActsAsTenant.with_tenant(@group.shop) do
        offers = WeeklyOffer.where(status: "published").where("orders_close_at > ?", Time.current)
          .joins(:weekly_offer_targets).where(weekly_offer_targets: { group_id: @group.id })
        @offers_pagy, @offers = pagy(:offset, offers.order(week_starts_on: :desc, id: :desc), page_key: "offers_page")
        @slots_pagy, @slots = pagy(:offset, matching_slots(@group), page_key: "slots_page")
      end
    end

    def matching_slots(group, current_slot_id: nil)
      slots = FulfillmentSlot.includes(:fulfillment_point).where(fulfillment_point_id: group.fulfillment_point_id)
        .joins(:fulfillment_point)
      available = slots.where(active: true, fulfillment_points: { active: true })
        .where("fulfillment_slots.closes_at > ? AND fulfillment_slots.ends_at > ?", Time.current, Time.current)
      available = available.or(slots.where(id: current_slot_id)) if current_slot_id
      available.order(:starts_at, :id)
    end

    def final_time(value)
      FulfillmentLocalTime.parse(value).iso8601(6)
    rescue ArgumentError
      raise GroupDeliveryWorkflow::InvalidAction
    end
end
