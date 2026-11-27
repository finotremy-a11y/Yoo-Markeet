class ProductCategorySelection
  def self.save!(product:, actor:, category_id:)
    unless actor && Current.session&.user_id == actor.id &&
        ActsAsTenant.current_tenant&.id == product.shop_id
      raise Pundit::NotAuthorizedError
    end

    Product.transaction do
      actor.lock!("FOR NO KEY UPDATE")
      session = Session.lock.find_by(id: Current.session.id, user_id: actor.id)
      raise Pundit::NotAuthorizedError unless actor.active? && session&.resume!

      ShopSelection.verify_locked_context!(session)
      Current.session = session
      product.shop.lock!
      policy = ProductPolicy.new(actor, product)
      raise Pundit::NotAuthorizedError unless product.new_record? ? policy.create? : policy.update?

      selected_id = parse_id!(product, category_id)
      unless selected_id.nil? || (product.persisted? && selected_id == product.product_category_id_in_database)
        category = ProductCategoryPolicy::Scope.new(actor, ProductCategory).resolve.lock.find_by(id: selected_id)
        unless category && ProductCategoryPolicy.new(actor, category).select?
          product.errors.add(:product_category, :inactive)
          raise ActiveRecord::RecordInvalid, product
        end
      end

      product.product_category_id = selected_id
      product.save!
    end
    product
  end

  def self.parse_id!(product, value)
    return if value.nil? || value == ""
    if (value.is_a?(String) || value.is_a?(Integer)) &&
        value.to_s.match?(/\A[1-9]\d{0,18}\z/) && value.to_i <= 9_223_372_036_854_775_807
      return value.to_i
    end

    product.errors.add(:product_category, :inactive)
    raise ActiveRecord::RecordInvalid, product
  end
  private_class_method :parse_id!
end
