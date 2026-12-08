require "test_helper"

class AccountPasswordsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActionMailer::TestHelper

  TURBO_HEADERS = { "Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml" }.freeze

  test "the change password page requires sign-in" do
    get edit_user_registration_url

    assert_redirected_to new_user_session_url
  end

  test "changing a password requires the current password and matching confirmation" do
    user = users(:one)
    sign_in user

    get edit_user_registration_url
    assert_response :success
    assert_select "h1", text: "Change Password"
    assert_select "form[action='#{user_registration_path}'] input[name='user[current_password]'][autocomplete='current-password']"

    change = { current_password: "password", password: "new-password", password_confirmation: "new-password" }

    put user_registration_url, params: { user: change.merge(current_password: "incorrect") }, headers: TURBO_HEADERS
    assert_response :unprocessable_content
    assert_select "#error_explanation[role='alert'] li", text: "Current password is invalid"
    assert user.reload.valid_password?("password")

    put user_registration_url, params: { user: change.merge(password_confirmation: "different-password") }, headers: TURBO_HEADERS
    assert_response :unprocessable_content
    assert_select "#error_explanation[role='alert'] li", text: /Password confirmation/
    assert user.reload.valid_password?("password")

    put user_registration_url, params: { user: change }, headers: TURBO_HEADERS
    assert_response :see_other
    assert_redirected_to root_url
    follow_redirect!
    assert_select "#profile-navigation"
    assert user.reload.valid_password?("new-password")
    refute user.valid_password?("password")
  end

  test "a signed-out user can reset their password using the emailed link once" do
    user = users(:one)

    get new_user_session_url
    assert_select "a[href='#{new_user_password_path}']", text: "Forgot Your Password?"

    get new_user_password_url
    assert_response :success
    assert_select "form[action='#{user_password_path}'] input[name='user[email]']"

    mail = capture_emails do
      post user_password_url, params: { user: { email: user.email } }, headers: TURBO_HEADERS
      assert_response :see_other
      assert_redirected_to new_user_session_url
    end.sole
    assert_equal [ user.email ], mail.to
    reset_link = Nokogiri::HTML(mail.body.decoded).at_css("a")["href"]

    get reset_link
    assert_response :success
    assert_select "h1", text: "Reset Password"
    form = css_select("form[action='#{user_password_path}']").sole
    token = form.at_css("input[name='user[reset_password_token]']")["value"]
    change = { reset_password_token: token, password: "recovered-password", password_confirmation: "recovered-password" }

    put user_password_url, params: { user: change }, headers: TURBO_HEADERS
    assert_response :see_other
    assert_redirected_to root_url
    follow_redirect!
    assert_select "#profile-navigation"
    assert user.reload.valid_password?("recovered-password")

    delete destroy_user_session_url
    put user_password_url, params: { user: change }, headers: TURBO_HEADERS
    assert_response :unprocessable_content
    assert_select "#error_explanation[role='alert'] li", text: "Reset password token is invalid"
  end
end
