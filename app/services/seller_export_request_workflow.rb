class SellerExportRequestWorkflow
  class Unavailable < StandardError; end
  Status = Data.define(:id, :domain, :state, :export_id)

  def self.enabled?(domain)
    key = { "orders" => :seller_order_export_enabled,
      "professional_customers" => :seller_professional_customer_export_enabled }[domain]
    key && Rails.configuration.x.seller_export_async_admission_enabled == true &&
      Rails.configuration.x.seller_export_async_worker_enabled == true &&
      Rails.configuration.x.public_send(key) == true
  end

  def self.read!(id:, shop:, actor:)
    raise Unavailable unless ActsAsTenant.current_tenant&.id == shop.id && Current.session&.user_id == actor&.id

    scope = SellerExportRenderAdmission.where(shop_id: shop.id, user_id: actor.id,
      captured_session_id: Current.session.id)
    admission = scope.find(positive_id!(id))
    raise Unavailable unless enabled?(admission.domain)

    policy = admission.domain == "orders" ? SellerOrderExportPolicy : SellerProfessionalCustomerExportPolicy
    SellerExportContext.with(shop: shop, actor: actor, enabled: true, policy: policy) do
      admission = scope.lock.find(admission.id)
      expected = [ admission.captured_session_id, admission.shop_id, admission.shop_context_version ]
      unless [ Current.session.id, Current.session.selected_shop_id, Current.session.shop_context_version ] == expected &&
          same_permissions?(admission, Current.shop_access) && enabled?(admission.domain)
        raise Unavailable
      end
      yield admission.domain if block_given?
      claim = SellerExportRenderClaim.lock.find_by(seller_export_render_admission_id: admission.id, shop_id: shop.id)
      state, export_id = state(admission, claim, actor)
      Status.new(id: admission.id, domain: admission.domain, state: state, export_id: export_id)
    end
  rescue ActiveRecord::RecordNotFound, Pundit::NotAuthorizedError, ShopSelection::StaleContext
    raise Unavailable, cause: nil
  end

  def self.guard_download!(id:, domain:, shop:, actor:)
    claim = SellerExportRenderClaim.joins(:seller_export_render_admission)
      .where(shop_id: shop.id, seller_export_render_admissions: { domain: domain })
      .find_by(published_export_id: positive_id!(id))
    return unless claim

    status = read!(id: claim.seller_export_render_admission_id, shop: shop, actor: actor)
    raise Unavailable unless status.state == :ready && status.export_id == positive_id!(id)
  end

  def self.positive_id!(id)
    value = id.to_s
    raise Unavailable unless value.match?(/\A[1-9]\d{0,18}\z/) && value.to_i <= 9_223_372_036_854_775_807

    value.to_i
  end
  private_class_method :positive_id!

  def self.same_permissions?(admission, access)
    if access.owner?
      admission.membership_id.nil? && admission.domain_permission_id.nil? && admission.exports_permission_id.nil?
    else
      admission.membership_id == access.membership.id &&
        SellerExportContext.permission_snapshot(access, admission.domain) == {
          admission.domain => admission.domain_permission_id, "exports" => admission.exports_permission_id
        }
    end
  end
  private_class_method :same_permissions?

  def self.state(admission, claim, actor)
    return [ :waiting, nil ] unless claim || admission.released_at
    return [ :failed, nil ] unless claim && claim.fencing_token == admission.fencing_token && !claim.failed_at
    return [ :waiting, nil ] unless claim.published_at
    return [ :failed, nil ] unless admission.released_at && admission.seller_export_render_slot_id.nil?

    model = admission.domain == "orders" ? SellerOrderExport : SellerProfessionalCustomerExport
    export = model.lock.find_by(id: claim.published_export_id, shop_id: admission.shop_id,
      user_id: actor.id, session_id: Current.session.id, shop_context_version: admission.shop_context_version)
    unless export && export.ready_at == claim.published_at && !export.invalidated_at && export.expires_at > Time.current
      return [ :failed, nil ]
    end

    [ :ready, export.id ]
  end
  private_class_method :state
end
