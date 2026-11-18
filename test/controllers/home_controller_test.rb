require "test_helper"

class HomeControllerTest < ActionDispatch::IntegrationTest
  test "root is public, localized, and uses the shared component" do
    get root_path

    assert_response :success
    assert_select "html[lang=fr]"
    assert_select "nav[aria-label='Navigation principale']"
    assert_select "h1", "Bienvenue sur YooMarkeet"
    assert_select "a[href='#{new_session_path}']", text: "Se connecter"
    assert_includes response.headers.fetch("Content-Security-Policy"), "object-src 'none'"
    assert_match(/nonce-[A-Za-z0-9+\/=]+/, response.headers.fetch("Content-Security-Policy"))
  end

  test "signed-in users see the account navigation" do
    sign_in_as(users(:one))

    get root_path

    assert_response :success
    assert_select "nav", text: /one@example.com/
    assert_select "form[action='#{session_path}']"
  end
end
