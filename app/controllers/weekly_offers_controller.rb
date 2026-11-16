class WeeklyOffersController < ApplicationController
  around_action :with_member_group

  def index
    @pagy, @offers = pagy(:offset, policy_scope(WeeklyOffer).where(status: %w[published closed])
      .joins(:weekly_offer_targets).where(weekly_offer_targets: { group_id: @group.id })
      .order(week_starts_on: :desc, id: :desc))
  end

  def show
    @offer = policy_scope(WeeklyOffer).where(status: %w[published closed])
      .joins(:weekly_offer_targets).where(weekly_offer_targets: { group_id: @group.id }).find(params[:id])
    authorize @offer
    snapshot = @offer.weekly_offer_events.find_by!(action: "published").event_data
    @items_pagy, @items = pagy(:offset, snapshot.fetch("products"), page_key: "items_page")
  end

  private
    def with_member_group
        response.headers["Cache-Control"] = "no-store"
      @group = ActsAsTenant.without_tenant do
        Group.joins(:group_memberships).where(status: "active",
          group_memberships: { user_id: Current.user.id, status: "active" }).find(params[:group_id])
      end
      ActsAsTenant.with_tenant(@group.shop) { yield }
    end
end
