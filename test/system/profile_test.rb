require "application_system_test_case"

class ProfileTest < ApplicationSystemTestCase
  include Devise::Test::IntegrationHelpers

  test "a signed-in user can change their password from the profile dropdown" do
    user = users(:one)
    sign_in user

    visit root_path
    within "#profile-navigation" do
      click_button "Profile"
      click_link "Change Password"
    end

    assert_current_path edit_user_registration_path
    fill_in "Current Password", with: "password"
    fill_in "New Password", with: "updated-password", exact: true
    fill_in "Confirm New Password", with: "updated-password"
    click_button "Save Changes"

    assert_current_path root_path
    assert_selector ".alert-success", text: "Your account has been updated successfully."
    assert user.reload.valid_password?("updated-password")
  end

  test "profile dropdown opens and logs out the signed in user" do
    user = users(:one)
    user.update!(role: :volunteer)
    sign_in user

    visit root_path
    within "#profile-navigation" do
      assert_no_button "Logout"
      click_button "Profile"
      assert_selector "button#profile-menu[aria-expanded='true']"
      within ".dropdown-menu.show" do
        click_button "Logout"
      end
    end

    assert_current_path root_path
    assert_no_selector "#profile-navigation"
    within "#authentication-navigation" do
      click_link "Sign up"
    end
    assert_current_path new_user_registration_path
    within "#authentication-navigation" do
      click_link "Login"
    end
    assert_current_path new_user_session_path
    assert_no_selector "#profile-navigation"
  end
end
