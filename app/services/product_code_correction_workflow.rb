class ProductCodeCorrectionWorkflow
  LIFETIME = 10.minutes
  PURPOSE = "product-code-correction"
  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super("Product code correction rejected: #{code}")
    end
  end

  def self.preview!(product_id:, new_code:, reason:, shop:, actor:)
    with_context(shop, actor) do
      product = find_product!(product_id, shop, actor)
      code, justification = validate_input!(product, new_code, reason)
      data = {
        "shop_id" => shop.id, "product_id" => product.id, "actor_id" => actor.id,
        "session_id" => Current.session.id, "context_version" => Current.session.shop_context_version,
        "previous_code" => product.code, "new_code" => code, "reason" => justification,
        "request_reference" => SecureRandom.uuid
      }
      { product: product, new_code: code, reason: justification,
        token: encryptor.encrypt_and_sign(data, purpose: PURPOSE, expires_in: LIFETIME) }
    end
  end

  def self.confirm!(product_id:, token:, password:, shop:, actor:)
    with_context(shop, actor) do
      raise Invalid, :password unless password.is_a?(String) && actor.authenticate(password)

      data = decrypt!(token)
      raise Invalid, :unavailable unless data.fetch("product_id").to_s == product_id.to_s
      unless data.values_at("shop_id", "actor_id", "session_id", "context_version") ==
          [ shop.id, actor.id, Current.session.id, Current.session.shop_context_version ]
        raise Invalid, :unavailable
      end
      product = find_product!(data.fetch("product_id"), shop, actor)
      existing = ProductCodeCorrection.find_by(request_reference: data.fetch("request_reference"), actor_id: actor.id, product_id: product.id)
      next existing if existing

      raise Invalid, :changed unless product.code == data.fetch("previous_code")
      code, reason = validate_input!(product, data.fetch("new_code"), data.fetch("reason"))
      ProductCodeReservation.create!(shop: shop, product: product, code: code)
      # Only this reauthenticated transaction bypasses the ordinary immutable-code callback.
      product.update_columns(code: code, updated_at: Time.current)
      correction = ProductCodeCorrection.create!(shop: shop, product: product, actor: actor,
        previous_code: data.fetch("previous_code"), new_code: code, reason: reason,
        request_reference: data.fetch("request_reference"))
      ProductImportPreview.where(shop_id: shop.id, state: "pending").delete_all
      correction
    end
  rescue ActiveRecord::RecordNotUnique => error
    cause = error.cause
    raise unless cause.is_a?(PG::UniqueViolation) &&
      cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == ProductCodeReservation::UNIQUE_INDEX

    raise Invalid, :reserved
  rescue ActiveRecord::RecordInvalid => error
    raise unless error.record.is_a?(ProductCodeReservation) && error.record.errors.of_kind?(:code, :taken)

    raise Invalid, :reserved
  end

  def self.with_context(shop, actor)
    unless Rails.configuration.x.product_code_correction_enabled && actor &&
        Current.session&.user_id == actor.id && ActsAsTenant.current_tenant&.id == shop.id
      raise Pundit::NotAuthorizedError
    end

    Product.transaction(requires_new: true) do
      actor.lock!("FOR NO KEY UPDATE")
      session = Session.lock.find_by(id: Current.session.id, user_id: actor.id)
      raise Pundit::NotAuthorizedError unless actor.active? && session&.resume!

      ShopSelection.verify_locked_context!(session)
      Current.session = session
      shop.lock!
      unless actor.seller? && shop.user_id == actor.id && shop.closed_at.nil? &&
          ShopAccess.resolve(user: actor)&.shop&.id == shop.id
        raise Pundit::NotAuthorizedError
      end
      yield
    end
  end
  private_class_method :with_context

  def self.find_product!(id, shop, actor)
    product = Product.where(shop_id: shop.id).lock.find(id)
    raise Pundit::NotAuthorizedError unless ProductCodeCorrectionPolicy.new(actor, product).create?

    product
  end
  private_class_method :find_product!

  def self.validate_input!(product, new_code, reason)
    raise Invalid, :invalid unless new_code.is_a?(String) && reason.is_a?(String) &&
      new_code.valid_encoding? && reason.valid_encoding? && !reason.include?("\0")

    code = new_code.gsub(/\A[ \t\r\n\f\v]+|[ \t\r\n\f\v]+\z/, "")
    justification = reason.strip
    raise Invalid, :invalid unless Product::CODE_PATTERN.match?(code) && justification.length.between?(10, 500)
    raise Invalid, :unchanged if code == product.code
    raise Invalid, :reserved if ProductCodeReservation.exists?(shop_id: product.shop_id, code: code)

    [ code, justification ]
  end
  private_class_method :validate_input!

  def self.decrypt!(token)
    raise Invalid, :unavailable unless token.is_a?(String) && token.bytesize <= 16_384

    encryptor.decrypt_and_verify(token, purpose: PURPOSE) || raise(Invalid, :unavailable)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    raise Invalid, :unavailable
  end
  private_class_method :decrypt!

  def self.encryptor
    key = Rails.application.key_generator.generate_key(PURPOSE, ActiveSupport::MessageEncryptor.key_len("aes-256-gcm"))
    ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: JSON)
  end
  private_class_method :encryptor
end
