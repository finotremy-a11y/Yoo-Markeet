module Admin
  class ProductReportsController < ApplicationController
    include ModerationAccess
    around_action :without_tenant

    def index
      authorize ProductReport, :index?
      reports = policy_scope(ProductReport)
      return render :index unless moderation_access_reason

      @pagy, @reports = pagy(:offset, reports.where(closed_at: nil).includes(:product).order(:created_at, :id))
      @reports.each { |report| log_moderation_access!(report) }
    end

    def access_queue
      authorize ProductReport, :index?
      redirect_to admin_product_reports_path, alert: (t("flash.reviews.access_reason_required") unless grant_moderation_access)
    end

    def show
      @report = policy_scope(ProductReport).includes(:product, :reporter).find(params[:id])
      authorize @report
      return redirect_to admin_product_reports_path, alert: t("flash.reviews.access_reason_required") unless moderation_access_reason

      log_moderation_access!(@report)
    end

    def close
      report = policy_scope(ProductReport).find(params[:id])
      authorize report
      log_moderation_access!(report)
      report.with_lock { report.update!(closed_at: Time.current) unless report.closed_at? }
      redirect_to admin_product_reports_path, notice: t("reports.closed")
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end
