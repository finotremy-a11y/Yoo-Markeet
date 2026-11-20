class StockLowMailer < ApplicationMailer
  include FilteredMailPayload

  # user_id: recipient (owner or collaborator holding `stock`); jobs enqueued before bloc 13 omit it.
  def low_stock(shop_id, inventory_id, user_id = nil)
    ActsAsTenant.without_tenant do
      shop = Shop.includes(:user).find(shop_id)
      @inventory = ProductInventory.includes(:product).find_by!(id: inventory_id, shop_id: shop.id)
      user = user_id ? User.find(user_id) : shop.user
      required_mail(
        to: user.alert_email_addresses,
        subject: I18n.t("mailers.stock_low.subject"),
        body: I18n.t("mailers.stock_low.body", product: @inventory.product.name, available: ExactQuantity.format(@inventory.available_quantity), unit: UnitOfMeasure.label(@inventory.product.unit_code))
      )
    end
  end
end
