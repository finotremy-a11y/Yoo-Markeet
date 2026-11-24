module ApplicationHelper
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
