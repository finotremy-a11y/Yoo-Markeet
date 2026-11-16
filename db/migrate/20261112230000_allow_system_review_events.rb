class AllowSystemReviewEvents < ActiveRecord::Migration[8.1]
  def change
    change_column_null :product_moderation_review_events, :actor_id, true
  end
end
