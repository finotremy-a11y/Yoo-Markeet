require "application_system_test_case"
require_relative "../support/group_order_test_setup"

class GroupOrdersSystemTest < ApplicationSystemTestCase
  include GroupOrderTestSetup

  setup do
    @previous_checkout_flag = Rails.configuration.x.order_checkout_enabled
    Rails.configuration.x.order_checkout_enabled = true
    build_group_order_scenario
    WeeklyOffer.where(id: @offer.id).update_all(status: "draft", published_at: nil)
    page.driver.browser.manage.window.resize_to(375, 812)
    Current.reset
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_checkout_flag
    ActsAsTenant.current_tenant = nil
    Current.reset
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "mobile publication, explicit personal checkout and collective consent preserve seller acceptance" do
    sign_in(@seller)
    visit seller_weekly_offer_path(@offer)
    click_link I18n.t("weekly_offers.preview")
    assert_text @group.name
    assert_text @product.name
    mail_count = ActionMailer::Base.deliveries.size
    click_button I18n.t("weekly_offers.confirm_publish")
    assert_text I18n.t("weekly_offers.published")
    assert_equal mail_count, ActionMailer::Base.deliveries.size
    click_button I18n.t("navigation.sign_out")

    sign_in(@buyer)
    within("footer nav[aria-label='#{I18n.t("home.footer_account")}']") do
      click_link I18n.t("navigation.groups"), href: groups_path
    end
    assert_current_path groups_path
    visit root_path
    within("header") { click_link I18n.t("navigation.groups"), href: groups_path }
    assert_current_path groups_path
    click_link @group.name
    click_link I18n.t("group_order_context.offers")
    click_link @offer.title
    click_link @product.name
    click_button I18n.t("cart.add")
    assert_text I18n.t("cart.saved")
    click_link I18n.t("group_order_context.choose")
    assert_text I18n.t("group_deliveries.individual_selected")
    click_button I18n.t("group_deliveries.choose", number: @delivery.id)
    assert_text I18n.t("group_deliveries.cart_saved")
    click_link I18n.t("cart.view")
    click_link I18n.t("checkout.choose")
    click_button I18n.t("checkout.select")
    assert_text I18n.t("group_order_context.summary", group: @group.name, offer: @offer.title)
    assert_text Money.new(120, "EUR").format
    click_button I18n.t("checkout.confirm")
    assert_text I18n.t("checkout.submitted")
    order = ActsAsTenant.with_tenant(@shop) { Order.find_by!(user: @buyer) }
    assert_equal "submitted", order.status
    assert_no_button I18n.t("orders.workflow.accept")
    assert_no_horizontal_overflow
    click_button I18n.t("navigation.sign_out")

    sign_in(@seller)
    visit group_delivery_path(@delivery)
    choose "group_delivery_proposal_target_slot_id_#{@target_slot.id}"
    set_local_time("group_delivery_proposal_final_at", @target_slot.starts_at)
    fill_in I18n.t("group_deliveries.reason"), with: "Nouvelle tournée convenue"
    click_button I18n.t("group_deliveries.propose")
    assert_text I18n.t("group_deliveries.proposed")
    assert_no_horizontal_overflow
    click_button I18n.t("navigation.sign_out")

    sign_in(@buyer)
    visit order_path(order)
    assert_text I18n.t("group_deliveries.new_agreements")
    click_button I18n.t("group_deliveries.accept")
    assert_text I18n.t("group_deliveries.response_saved")
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "submitted", order.reload.status
      assert_nil order.confirmed_fulfillment
      assert_equal @target_slot.id, order.fulfillment_slot_id
    end
    assert_no_horizontal_overflow
    click_button I18n.t("navigation.sign_out")

    sign_in(@seller)
    visit seller_order_path(order)
    assert_equal @target_slot.starts_at, Time.iso8601(find("#fulfillment_at", visible: :all).value)
    click_button I18n.t("orders.workflow.accept"), exact: true
    assert_text I18n.t("orders.workflow.saved")
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "accepted", order.reload.status
      assert_equal @target_slot.starts_at, order.confirmed_fulfillment_at
    end
    assert_no_horizontal_overflow
  end

  private
    def sign_in(user)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_text "Se déconnecter"
    end

    def set_local_time(id, time)
      value = time.in_time_zone("Paris").strftime("%Y-%m-%dT%H:%M")
      page.execute_script("arguments[0].value = arguments[1]; arguments[0].dispatchEvent(new Event('input', { bubbles: true }))",
        find("##{id}"), value)
      assert_field id, with: value
    end

    def assert_no_horizontal_overflow
      assert_equal 375, page.evaluate_script("window.innerWidth")
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
      ids = all("[id]", visible: :all).map { |element| element[:id] }
      assert_equal ids.uniq, ids
    end
end
