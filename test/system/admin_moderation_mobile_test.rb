require "application_system_test_case"

class AdminModerationMobileTest < ApplicationSystemTestCase
  test "an administrator signs in by clicking the recovery code submit button" do
    assert_recovery_code_click
  end

  test "an administrator clicks the recovery code submit button on mobile" do
    page.driver.browser.manage.window.resize_to(375, 812)
    assert_recovery_code_click
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "an MFA administrator can review a product on mobile" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme à modérer")
    product = ActsAsTenant.with_tenant(shop) { Product.create!(name: "Produit à modérer", published: true) }
    admin = users(:two)

    page.driver.browser.manage.window.resize_to(375, 812)
    authenticate_and_promote_admin(admin)
    visit admin_products_path
    assert_equal 375, page.evaluate_script("window.innerWidth")
    assert_no_horizontal_overflow
    assert_text "Motif de consultation administrative"
    page.execute_script(<<~JS, "Contrôle de la fiche")
      const field = document.querySelector("#access_reason");
      field.value = arguments[0];
      field.dispatchEvent(new Event("input", { bubbles: true }));
      field.dispatchEvent(new Event("change", { bubbles: true }));
    JS
    assert_field "access_reason", with: "Contrôle de la fiche"
    page.execute_script("document.querySelector('#access_reason').form.requestSubmit()")
    assert_no_field "Motif de consultation administrative", wait: 10
    assert_current_path admin_products_path
    assert_no_field "Motif de consultation administrative"
    assert_no_horizontal_overflow
    assert_text "Produit à modérer"

    review_link = find_link("Examiner la fiche", href: admin_product_path(product))
    page.execute_script("arguments[0].click()", review_link)
    assert_current_path admin_product_path(product)
    assert_no_horizontal_overflow
    assert_text "Ferme à modérer"
    assert_text "Corrections attendues"
    assert_button "Enregistrer la décision"
    assert PlatformAdminAccessLog.exists?(actor: admin, subject_type: "Product", subject_id: product.id.to_s,
      reason: "Contrôle de la fiche")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private
    def assert_recovery_code_click
      admin = users(:two)
      admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé de test")
      recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
      PlatformAdminPromotion.call(user: admin)

      visit new_session_path
      fill_in "Adresse e-mail", with: admin.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_current_path new_platform_mfa_session_path
      fill_in "Code de récupération", with: recovery_code
      assert_field "Code de récupération", with: recovery_code
      button = find_button("Utiliser ce code")
      page.execute_script(<<~JS, button)
        sessionStorage.removeItem("recoveryButtonTrustedClick");
        arguments[0].addEventListener("click", event => {
          sessionStorage.setItem("recoveryButtonTrustedClick", String(event.isTrusted));
        }, { once: true });
      JS
      click_button "Utiliser ce code"
      assert_current_path root_path, wait: 10
      assert_equal "true", page.evaluate_script("sessionStorage.getItem('recoveryButtonTrustedClick')")
      assert admin.sessions.where.not(mfa_verified_at: nil).exists?
      assert_not MfaRecoveryCode.consume!(user: admin, code: recovery_code)
    end

    def authenticate_and_promote_admin(admin)
      admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé de test")
      recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
      PlatformAdminPromotion.call(user: admin)

      visit new_session_path
      fill_in "Adresse e-mail", with: admin.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_current_path new_platform_mfa_session_path
      page.execute_script(<<~JS, recovery_code)
        const field = document.querySelector("#recovery_code");
        field.value = arguments[0];
        field.dispatchEvent(new Event("input", { bubbles: true }));
        field.dispatchEvent(new Event("change", { bubbles: true }));
      JS
      assert_field "recovery_code", with: recovery_code
      page.execute_script("document.querySelector('#recovery_code').form.requestSubmit()")
      assert_current_path root_path, wait: 10
      assert admin.sessions.where.not(mfa_verified_at: nil).exists?
    end

    def assert_no_horizontal_overflow
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    end
end
