class SellerApplicationDocumentsController < ApplicationController
  rate_limit to: 10, within: 1.hour, only: %i[create replace], with: -> { redirect_to seller_application_path, alert: t("flash.rate_limited") }
  before_action :set_document, only: %i[show destroy replace]

  def create
    application = Current.user.seller_application
    return redirect_to new_seller_application_path unless application

    application.with_lock do
      authorize application, :update?
      version = application.editable_version
      return redirect_to seller_application_path, alert: t("flash.seller_applications.not_editable") unless version

      requirement = SellerDocumentRequirement.for_version(version).find(params.require(:seller_document_requirement_id))
      @document = version.documents.build(
        seller_document_requirement: requirement,
        requirement_name: requirement.name,
        file: params[:file]
      )
      authorize @document

      if @document.save
        application.events.create!(
          actor: Current.user,
          seller_application_version: version,
          event_type: "document_uploaded",
          from_status: application.status,
          to_status: application.status,
          reason: requirement.name,
          occurred_at: Time.current
        )
        ScanSellerApplicationDocumentJob.perform_later(@document.id)
        redirect_to edit_seller_application_path, notice: t("flash.seller_applications.document_queued")
      else
        @seller_application = application
        @version = version
        @document.errors.full_messages.each { |message| @version.errors.add(:base, message) }
        @legal_forms = SellerApplicationClassification.active.of_type("legal_form").order(:name)
        @activities = SellerApplicationClassification.active.of_type("activity").order(:name)
        @requirements = SellerDocumentRequirement.for_version(version).order(:name)
        @documents = version.documents.includes(file_attachment: :blob)
        render "seller_applications/edit", status: :unprocessable_entity
      end
    end
  end

  def show
    authorize @document
    application = @document.seller_application_version.seller_application
    if Current.user.platform_admin?
      reason = admin_access_reason(application)
      raise Pundit::NotAuthorizedError unless reason
      PlatformAdminAccessLog.record_access!(actor: Current.user, subject: @document, reason: reason)
    end

    send_data @document.file.download, filename: @document.file.filename.sanitized, type: @document.file.content_type, disposition: "attachment"
  end

  def replace
    application = @document.seller_application_version.seller_application
    application.with_lock do
      @document.reload
      Current.user.reload
      authorize @document
      if SellerApplicationDocument.exists?(replaces_document_id: @document.id)
        return redirect_to seller_application_path, alert: t("flash.seller_applications.replacement_pending")
      end

      replacement = @document.seller_application_version.documents.build(
        seller_document_requirement: @document.seller_document_requirement,
        requirement_name: @document.requirement_name,
        replaces_document: @document,
        file: params[:file]
      )
      if replacement.save
        application.events.create!(
          actor: Current.user, seller_application_version: replacement.seller_application_version,
          event_type: "document_uploaded", from_status: application.status, to_status: application.status,
          reason: replacement.requirement_name, occurred_at: Time.current
        )
        ScanSellerApplicationDocumentJob.perform_later(replacement.id)
        redirect_to seller_application_path, notice: t("flash.seller_applications.document_queued")
      else
        redirect_to seller_application_path, alert: replacement.errors.full_messages.to_sentence
      end
    end
  end

  def destroy
    authorize @document
    application = @document.seller_application_version.seller_application
    application.with_lock do
      Current.user.reload
      authorize application, :update?
      version = @document.seller_application_version
      requirement_name = @document.requirement_name
      @document.destroy!
      application.events.create!(
        actor: Current.user,
        seller_application_version: version,
        event_type: "document_removed",
        from_status: application.status,
        to_status: application.status,
        reason: requirement_name,
        occurred_at: Time.current
      )
      redirect_to edit_seller_application_path, notice: t("flash.seller_applications.document_removed")
    end
  end

  private
    def set_document
      @document = policy_scope(SellerApplicationDocument).includes(:seller_application_version, file_attachment: :blob).find(params[:id])
    end

    def admin_access_reason(application)
      access = session[:seller_application_admin_access]
      return unless access && access["application_id"] == application.id && access["expires_at"].to_i > Time.current.to_i

      access["reason"]
    end
end
