module Admin
  class ModerationReviewsController < ApplicationController
    include ModerationAccess
    around_action :without_tenant
    before_action :set_review, except: %i[index access_queue]

    def index
      authorize ProductModerationReview, :index?
      reviews = policy_scope(ProductModerationReview)
      return render :index unless moderation_access_reason

      reviews = reviews.where.not(status: %w[decided superseded])
        .includes(:product, :shop).order(urgent: :desc, decision_due_on: :asc, id: :asc)
      @pagy, @reviews = pagy(:offset, reviews)
      @reviews.each { |review| log_moderation_access!(review) }
    end

    def access_queue
      authorize ProductModerationReview, :index?
      redirect_to admin_moderation_reviews_path, alert: (t("flash.reviews.access_reason_required") unless grant_moderation_access)
    end

    def show
      authorize @review
      return redirect_to admin_moderation_reviews_path, alert: t("flash.reviews.access_reason_required") unless moderation_access_reason

      log_moderation_access!(@review)
      @pagy, @events = pagy(:offset, @review.events.order(id: :desc))
      @attachments = policy_scope(ProductReviewAttachment).where(product_moderation_review: @review).includes(:blob).order(:id).to_a
      @superseded_measure = @review.product.moderation_events.order(id: :desc).pick(:id) != @review.product_moderation_event_id
    end

    def acknowledge
      change_review do
        ProductModerationReviewWorkflow.acknowledge!(review: @review, actor: Current.user) do |review|
          ProductModerationReviewMailer.manual_receipt(review.id).deliver_now
        end
      end
    end

    def request_information
      change_review { ProductModerationReviewWorkflow.request_information!(review: @review, actor: Current.user, message: params[:message]) }
    end

    def prioritize
      change_review do
        ProductModerationReviewWorkflow.prioritize!(review: @review, actor: Current.user,
          urgent: params[:urgent] == "1", reason: params[:message])
      end
    end

    def extend_deadline
      change_review do
        ProductModerationReviewWorkflow.extend_deadline!(review: @review, actor: Current.user,
          new_deadline: Date.iso8601(params[:deadline].to_s), reason: params[:message]) do |review, event|
          ProductModerationReviewMailer.update(review.id, event.id).deliver_now
        end
      end
    end

    def decide
      change_review do
        ProductModerationReviewWorkflow.decide!(review: @review, actor: Current.user, outcome: params[:outcome],
          reason: params[:reason], corrections: params[:corrections])
      end
    end

    def supersede
      change_review { ProductModerationReviewWorkflow.supersede!(review: @review, actor: Current.user, reason: params[:message]) }
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end

      def set_review
        @review = policy_scope(ProductModerationReview).includes(:shop, :product).find(params[:id])
      end

      def change_review
        authorize @review, :manage?
        log_moderation_access!(@review)
        ActsAsTenant.with_tenant(@review.shop) do
          yield
          event_type = {
            "request_information" => "information_requested",
            "decide" => "decided"
          }[action_name]
          if event_type
            event = @review.events.where(event_type: event_type).order(id: :desc).first!
            ModerationNotificationJob.perform_later("review", @review.shop_id, event.id)
          end
        end
        redirect_to admin_moderation_review_path(@review), notice: t("flash.reviews.updated")
      rescue ArgumentError, AASM::InvalidTransition, ActiveRecord::RecordInvalid
        redirect_to admin_moderation_review_path(@review), alert: t("flash.reviews.invalid")
      end
  end
end
