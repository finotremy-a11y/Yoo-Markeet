module Admin
  class SellerApplicationsController < ApplicationController
    rate_limit to: 20, within: 1.hour, only: %i[request_information accept reject], with: -> { redirect_to admin_seller_applications_path, alert: t("flash.rate_limited") }
    before_action :set_seller_application, only: %i[show access request_information accept reject]

    def index
      authorize SellerApplication, :index?
      applications = policy_scope(SellerApplication)
      access = session[:seller_application_queue_access]
      unless access && access["expires_at"].to_i > Time.current.to_i
        @queue_access_reason_required = true
        @seller_applications = []
        return render :index
      end

      applications = applications.where.not(status: "draft").includes(:user, :versions).order(created_at: :desc)
      @pagy, @seller_applications = pagy(:offset, applications)
      @seller_applications.each do |application|
        PlatformAdminAccessLog.record_access!(actor: Current.user, subject: application, reason: access["reason"])
      end
    end

    def access_queue
      authorize SellerApplication, :index?
      reason = params[:access_reason].to_s.strip
      if reason.blank? || reason.length > 500
        return redirect_to admin_seller_applications_path, alert: t("flash.seller_applications.access_reason_required")
      end

      session[:seller_application_queue_access] = { "reason" => reason, "expires_at" => 10.minutes.from_now.to_i }
      redirect_to admin_seller_applications_path
    end

    def show
      authorize @seller_application
      reason = admin_access_reason
      unless reason
        @access_reason_required = true
        return render :show
      end

      PlatformAdminAccessLog.record_access!(actor: Current.user, subject: @seller_application, reason: reason)
      @version = @seller_application.current_version
      @events = @seller_application.events.includes(:actor, :seller_application_version)
      @documents = @version.documents.includes(:seller_document_requirement, file_attachment: :blob)
    end

    def access
      authorize @seller_application, :access?
      reason = params[:access_reason].to_s.strip
      if reason.blank? || reason.length > 500
        return redirect_to admin_seller_application_path(@seller_application), alert: t("flash.seller_applications.access_reason_required")
      end

      session[:seller_application_admin_access] = {
        "application_id" => @seller_application.id,
        "reason" => reason,
        "expires_at" => 10.minutes.from_now.to_i
      }
      redirect_to admin_seller_application_path(@seller_application)
    end

    def request_information
      authorize @seller_application
      log_admin_access!
      if @seller_application.request_information!(actor: Current.user, reason: params[:reason])
        SellerApplicationMailer.information_requested(@seller_application, params[:reason]).deliver_later
        redirect_to admin_seller_application_path(@seller_application), notice: t("flash.seller_applications.information_requested")
      else
        redirect_to admin_seller_application_path(@seller_application), alert: t("flash.seller_applications.reason_required")
      end
    end

    def accept
      authorize @seller_application
      log_admin_access!
      if @seller_application.accept_application!(actor: Current.user)
        SellerApplicationMailer.accepted(@seller_application).deliver_later
        redirect_to admin_seller_application_path(@seller_application), notice: t("flash.seller_applications.accepted")
      else
        redirect_to admin_seller_application_path(@seller_application), alert: t("flash.seller_applications.documents_not_ready")
      end
    end

    def reject
      authorize @seller_application
      log_admin_access!
      if @seller_application.reject_application!(actor: Current.user, reason: params[:reason])
        SellerApplicationMailer.rejected(@seller_application, params[:reason]).deliver_later
        redirect_to admin_seller_application_path(@seller_application), notice: t("flash.seller_applications.rejected")
      else
        redirect_to admin_seller_application_path(@seller_application), alert: t("flash.seller_applications.reason_required")
      end
    end

    private
      def set_seller_application
        @seller_application = policy_scope(SellerApplication).find(params[:id])
      end

      def admin_access_reason
        access = session[:seller_application_admin_access]
        return unless access && access["application_id"] == @seller_application.id && access["expires_at"].to_i > Time.current.to_i

        access["reason"]
      end

      def log_admin_access!
        reason = admin_access_reason
        raise Pundit::NotAuthorizedError unless reason

        PlatformAdminAccessLog.record_access!(actor: Current.user, subject: @seller_application, reason: reason)
      end
  end
end
