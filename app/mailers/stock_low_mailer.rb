class StockLowMailer < ApplicationMailer
  include FilteredMailPayload

  def low_stock(shop_id, inventory_id)
    ActsAsTenant.without_tenant do
      shop = Shop.includes(:user).find(shop_id)
      @inventory = ProductInventory.includes(:product).find_by!(id: inventory_id, shop_id: shop.id)
      user = shop.user
      required_mail(
        to: user.alert_email_addresses,
        subject: I18n.t("mailers.stock_low.subject"),
        body: I18n.t("mailers.stock_low.body", product: @inventory.product.name, available: ExactQuantity.format(@inventory.available_quantity), unit: UnitOfMeasure.label(@inventory.product.unit_code))
      )
    end
  end
end
