module ApplicationHelper
  def message_author_label(message, conversation:)
    if message.author.account_closed_at?
      t("accounts.closed_display_name")
    elsif message.shop_sender_first_name.present?
      t("messaging.shop_sender", first_name: message.shop_sender_first_name, shop: conversation.shop.name)
    else
      t("messaging.sender", number: message.author_id)
    end
  end

  def shop_context_form_with(**options, &block)
    form_with(**options) do |form|
      safe_join([ hidden_field_tag(:shop_context_version, Current.session&.shop_context_version), capture(form, &block) ])
    end
  end

  def shop_context_button_to(name, options = {}, html_options = {})
    params = (html_options[:params] || {}).merge(shop_context_version: Current.session&.shop_context_version)
    button_to(name, options, html_options.merge(params:))
  end
end
