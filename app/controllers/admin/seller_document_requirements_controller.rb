module Admin
  class SellerDocumentRequirementsController < ApplicationController
    def index
      authorize SellerDocumentRequirement, :index?
      @requirements = policy_scope(SellerDocumentRequirement).includes(:legal_form, :activity).order(:name)
      @requirement = SellerDocumentRequirement.new
      load_classifications
    end

    def create
      @requirement = SellerDocumentRequirement.new(requirement_params)
      authorize @requirement
      if @requirement.save
        redirect_to admin_seller_document_requirements_path, notice: t("flash.seller_applications.requirement_created")
      else
        load_requirements
        load_classifications
        render :index, status: :unprocessable_entity
      end
    end

    def update
      @requirement = policy_scope(SellerDocumentRequirement).find(params[:id])
      authorize @requirement
      if @requirement.update(requirement_params)
        redirect_to admin_seller_document_requirements_path, notice: t("flash.seller_applications.requirement_updated")
      else
        load_requirements
        load_classifications
        render :index, status: :unprocessable_entity
      end
    end

    private
      def requirement_params
        params.require(:seller_document_requirement).permit(:legal_form_id, :activity_id, :name, :description, :required, :active)
      end

      def load_requirements
        @requirements = policy_scope(SellerDocumentRequirement).includes(:legal_form, :activity).order(:name)
      end

      def load_classifications
        @legal_forms = SellerApplicationClassification.active.of_type("legal_form").order(:name)
        @activities = SellerApplicationClassification.active.of_type("activity").order(:name)
      end
  end
end
