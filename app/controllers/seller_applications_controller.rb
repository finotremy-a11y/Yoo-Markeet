class SellerApplicationsController < ApplicationController
  rate_limit to: 5, within: 1.hour, only: %i[create submit], with: -> { redirect_to new_seller_application_path, alert: t("flash.rate_limited") }
  before_action :set_seller_application, only: %i[show edit update submit]

  def new
    @seller_application = SellerApplication.new
    authorize @seller_application, :create?
    @version = @seller_application.versions.build(version_number: 1, contact_email: Current.user.email_address)
    load_form_options
  end

  def create
    Current.user.with_lock do
      @seller_application = Current.user.build_seller_application
      authorize @seller_application, :create?
      @version = @seller_application.versions.build(application_version_params)
      @version.contact_email = Current.user.email_address

      if @seller_application.save
        @seller_application.events.create!(actor: Current.user, event_type: "draft_created", occurred_at: Time.current)
        redirect_to edit_seller_application_path, notice: t("flash.seller_applications.draft_created")
      else
        load_form_options
        render :new, status: :unprocessable_entity
      end
    end
  end

  def show
    return redirect_to new_seller_application_path unless @seller_application

    authorize @seller_application
    @version = @seller_application.current_version
  end

  def edit
    return redirect_to new_seller_application_path unless @seller_application

    authorize @seller_application
    @seller_application.with_lock { @version = @seller_application.editable_version }
    return redirect_to seller_application_path, alert: t("flash.seller_applications.not_editable") unless @version

    load_form_options
  end

  def update
    return redirect_to new_seller_application_path unless @seller_application

    authorize @seller_application
    @seller_application.with_lock do
      @version = @seller_application.editable_version
      return redirect_to seller_application_path, alert: t("flash.seller_applications.not_editable") unless @version

      @version.contact_email = Current.user.email_address
      if @version.update(application_version_params)
        changed_fields = @version.saved_changes.keys - [ "updated_at" ]
        if changed_fields.any?
          @seller_application.events.create!(
            actor: Current.user,
            seller_application_version: @version,
            event_type: "application_updated",
            from_status: @seller_application.status,
            to_status: @seller_application.status,
            occurred_at: Time.current
          )
        end
        redirect_to edit_seller_application_path, notice: t("flash.seller_applications.updated")
      else
        load_form_options
        render :edit, status: :unprocessable_entity
      end
    end
  end

  def submit
    return redirect_to new_seller_application_path unless @seller_application

    authorize @seller_application, :submit?
    if @seller_application.submit_application!(actor: Current.user)
      SellerApplicationMailer.received(@seller_application).deliver_later
      redirect_to seller_application_path, notice: t("flash.seller_applications.submitted")
    else
      @version = @seller_application.current_version
      load_form_options
      render :edit, status: :unprocessable_entity
    end
  end

  private
    def set_seller_application
      @seller_application = Current.user.seller_application
    end

    def application_version_params
      params.require(:seller_application_version).permit(
        :legal_form_id, :activity_id, :contact_name, :contact_phone, :business_name, :siret, :vat_number,
        :activity_description, :address_line_1, :address_line_2, :postal_code, :city, :products_description
      )
    end

    def load_form_options
      @legal_forms = SellerApplicationClassification.active.of_type("legal_form").order(:name)
      @activities = SellerApplicationClassification.active.of_type("activity").order(:name)
      @requirements = @version.persisted? ? SellerDocumentRequirement.for_version(@version).order(:name) : SellerDocumentRequirement.none
      @documents = @version.documents.includes(:seller_document_requirement, file_attachment: :blob)
    end
end
