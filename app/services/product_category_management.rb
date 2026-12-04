class ProductCategoryManagement
  class Invalid < StandardError; end
  class JournalFailure < StandardError; end

  def self.enabled?
    Rails.configuration.x.product_category_management_enabled == true
  end

  def self.create!(actor:, name:, reason:)
    change!(actor:, reason:) do |reason_text|
      category = ProductCategory.create!(name:)
      record_event!(product_category: category, actor:, action: "created", reason: reason_text, new_name: category.name)
      category
    end
  end

  def self.rename!(actor:, category:, name:, reason:)
    change!(actor:, reason:) do |reason_text|
      category.lock!
      previous_name = category.name
      category.name = name
      raise Invalid, "Name must change" if category.name == previous_name

      category.save!
      record_event!(product_category: category, actor:, action: "renamed", reason: reason_text,
        previous_name:, new_name: category.name)
      category
    end
  end

  def self.archive!(actor:, category:, reason:)
    change!(actor:, reason:) do |reason_text|
      category.lock!
      raise Invalid, "Category already archived" if category.archived_at?

      category.update!(archived_at: Time.current)
      record_event!(product_category: category, actor:, action: "archived", reason: reason_text,
        previous_name: category.name)
      category
    end
  end

  def self.change!(actor:, reason:)
    raise Pundit::NotAuthorizedError unless enabled?
    raise Invalid, "Invalid reason" unless reason.is_a?(String) && reason.strip.present? && reason.strip.length <= 500

    ProductCategory.transaction(requires_new: true) do
      raise Pundit::NotAuthorizedError unless enabled?

      begin
        RetentionHold.authorize!(actor, lock: true)
      rescue SecurityError
        raise Pundit::NotAuthorizedError
      end
      yield reason.strip
    end
  end
  private_class_method :change!

  def self.record_event!(**attributes)
    ProductCategoryEvent.create!(**attributes)
  rescue ActiveRecord::RecordInvalid => error
    Rails.logger.error("Category journal write failed: #{error.class}")
    raise JournalFailure, "Category journal write failed"
  end
  private_class_method :record_event!
end
