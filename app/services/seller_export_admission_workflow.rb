class SellerExportAdmissionWorkflow
  class Disabled < StandardError; end
  class Saturated < StandardError; end
  class InvalidRequest < StandardError; end

  def self.request!(shop:, actor:, domain:, format:, from: nil, to: nil)
    raise Disabled unless Rails.configuration.x.seller_export_async_admission_enabled == true
    raise InvalidRequest if ApplicationRecord.connection.transaction_open?

    policy, enabled = case domain
    when "orders"
      [ SellerOrderExportPolicy, Rails.configuration.x.seller_order_export_enabled ]
    when "professional_customers"
      [ SellerProfessionalCustomerExportPolicy, Rails.configuration.x.seller_professional_customer_export_enabled ]
    else
      raise InvalidRequest
    end
    raise InvalidRequest unless %w[csv pdf].include?(format)

    first, last = dates!(domain, from, to)
    session = Current.session
    snapshot = [ session&.id, session&.selected_shop_id, session&.shop_context_version ]
    unless snapshot.all? && snapshot[1] == shop.id && snapshot[2].positive?
      raise Pundit::NotAuthorizedError
    end

    ApplicationRecord.uncached do
      SellerExportContext.with(shop: shop, actor: actor, enabled: enabled, policy: policy) do
        locked_session = Current.session
        unless [ locked_session.id, locked_session.selected_shop_id, locked_session.shop_context_version ] == snapshot
          raise ShopSelection::StaleContext
        end

        # The fixed rows serialize admission across tenants and processes. No timeout reclaims occupancy.
        SellerExportRenderSlot.insert_all([ { id: 1 }, { id: 2 } ])
        slots = SellerExportRenderSlot.order(:id).lock.to_a
        raise InvalidRequest unless slots.map(&:id) == [ 1, 2 ]

        occupied = ActsAsTenant.without_tenant do
          SellerExportRenderAdmission.where(released_at: nil).pluck(:shop_id, :seller_export_render_slot_id)
        end
        raise Saturated if occupied.any? { |shop_id, _| shop_id == shop.id }

        slot = slots.find { |candidate| occupied.none? { |_, slot_id| slot_id == candidate.id } }
        raise Saturated unless slot

        access = Current.shop_access
        permissions = SellerExportContext.permission_snapshot(access, domain)
        admission = SellerExportRenderAdmission.create!(
          shop: shop, user: actor, session: locked_session, captured_session_id: locked_session.id,
          seller_export_render_slot: slot, shop_context_version: snapshot[2],
          membership_id: access.staff? ? access.membership.id : nil,
          domain_permission_id: permissions[domain], exports_permission_id: permissions["exports"],
          domain: domain, format: format, from_date: first, to_date: last,
          fencing_token: SecureRandom.uuid
        )
        SellerExportOutbox.create!(shop: shop, seller_export_render_admission: admission, dispatch_after: Time.current)
        admission
      end
    end
  end

  def self.dates!(domain, from, to)
    if domain == "professional_customers"
      raise InvalidRequest unless from.nil? && to.nil?

      return [ nil, nil ]
    end
    unless [ from, to ].all? { it.is_a?(String) && it.match?(/\A\d{4}-\d{2}-\d{2}\z/) }
      raise InvalidRequest
    end
    first, last = Date.iso8601(from), Date.iso8601(to)
    raise InvalidRequest unless last >= first && (last - first).to_i < 90

    [ first, last ]
  rescue Date::Error
    raise InvalidRequest
  end
  private_class_method :dates!
end
