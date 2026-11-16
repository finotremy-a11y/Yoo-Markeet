require "test_helper"

class HomePageComponentTest < ViewComponent::TestCase
  test "shows a sign-in action to guests" do
    render_inline(HomePageComponent.new(signed_in: false))

    assert_selector "h1", text: "Bienvenue sur YooMarkeet"
    assert_selector "a", text: "Se connecter"
  end

  test "does not show a second sign-in action to signed-in users" do
    render_inline(HomePageComponent.new(signed_in: true))

    assert_selector "h1", text: "Bienvenue sur YooMarkeet"
    assert_no_selector "a", text: "Se connecter"
  end
end
