class ProductModerationMailer < ApplicationMailer
  def decision(event_id)
    ActsAsTenant.without_tenant do
      @event = ProductModerationEvent.includes(product: { shop: :user }).find(event_id)
      @product = @event.product
      required_mail to: @product.shop.user.email_address, subject: I18n.t("mailers.product_moderation.subject")
    end
  end
end
