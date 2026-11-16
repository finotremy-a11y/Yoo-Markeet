require "application_system_test_case"

class HomeTest < ApplicationSystemTestCase
  test "guest can open the French sign-in form from the homepage" do
    visit root_path

    assert_selector "html[lang=fr]"
    assert_selector "h1", text: "Bienvenue sur YooMarkeet"

    within "header nav" do
      click_link "Se connecter"
    end

    assert_current_path new_session_path
    assert_selector "h1", text: "Connexion"
    assert_selector "label", text: "Adresse e-mail"
  end
end
