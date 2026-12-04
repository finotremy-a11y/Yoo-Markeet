# == Schema Information
#
# Table name: product_category_events
#
#  id                  :bigint           not null, primary key
#  action              :string           not null
#  new_name            :string(200)
#  previous_name       :string(200)
#  reason              :string(500)      not null
#  created_at          :datetime         not null
#  actor_id            :bigint           not null
#  product_category_id :bigint           not null
#
# Indexes
#
#  index_category_events_on_category_and_time            (product_category_id,created_at,id)
#  index_category_events_on_time                         (created_at,id)
#  index_product_category_events_on_actor_id             (actor_id)
#  index_product_category_events_on_product_category_id  (product_category_id)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id) ON DELETE => restrict
#  fk_rails_...  (product_category_id => product_categories.id) ON DELETE => restrict
#
class ProductCategoryEvent < ApplicationRecord
  belongs_to :product_category
  belongs_to :actor, class_name: "User"

  validates :action, inclusion: { in: %w[created renamed archived] }
  validates :reason, presence: true, length: { maximum: 500 }
  validates :previous_name, :new_name, length: { maximum: 200 }, allow_nil: true

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      throw :abort
    end
end
