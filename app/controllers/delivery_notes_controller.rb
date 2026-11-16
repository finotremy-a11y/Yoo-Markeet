class DeliveryNotesController < ApplicationController
  around_action :without_tenant

  def show
    @note = policy_scope(DeliveryNote).includes(:shop, :order, :professional_customer).find(params[:id])
    authorize @note
    response.headers["Cache-Control"] = "no-store"
    @pagy, @items = pagy(:offset, @note.snapshot.fetch("items"))
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
