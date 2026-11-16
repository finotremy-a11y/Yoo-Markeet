module Admin
  class SellerApplicationClassificationsController < ApplicationController
    def index
      authorize SellerApplicationClassification, :index?
      @classifications = policy_scope(SellerApplicationClassification).order(:classification_type, :name)
      @classification = SellerApplicationClassification.new
    end

    def create
      @classification = SellerApplicationClassification.new(classification_params)
      authorize @classification
      if @classification.save
        redirect_to admin_seller_application_classifications_path, notice: t("flash.seller_applications.classification_created")
      else
        load_classifications
        render :index, status: :unprocessable_entity
      end
    end

    def update
      @classification = policy_scope(SellerApplicationClassification).find(params[:id])
      authorize @classification
      if @classification.update(classification_params)
        redirect_to admin_seller_application_classifications_path, notice: t("flash.seller_applications.classification_updated")
      else
        load_classifications
        render :index, status: :unprocessable_entity
      end
    end

    private
      def classification_params
        params.require(:seller_application_classification).permit(:classification_type, :name, :active)
      end

      def load_classifications
        @classifications = policy_scope(SellerApplicationClassification).order(:classification_type, :name)
      end
  end
end
