# frozen_string_literal: true

require "test_helper"

class EntraIdSsoTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  TENANT_ID = "tenant-one"
  CLIENT_ID = "client-one"
  CLIENT_SECRET = "secret-one"

  setup do
    @original_env = {
      "PASS_PROTECT_ENTRA_TENANT_ID" => ENV["PASS_PROTECT_ENTRA_TENANT_ID"],
      "PASS_PROTECT_ENTRA_CLIENT_ID" => ENV["PASS_PROTECT_ENTRA_CLIENT_ID"],
      "PASS_PROTECT_ENTRA_CLIENT_SECRET" => ENV["PASS_PROTECT_ENTRA_CLIENT_SECRET"],
      "PASS_PROTECT_ENTRA_AUTO_REDIRECT" => ENV["PASS_PROTECT_ENTRA_AUTO_REDIRECT"]
    }
    @original_omniauth_test_mode = OmniAuth.config.test_mode
    OmniAuth.config.test_mode = true
    @user = users(:two)
  end

  teardown do
    @original_env.each do |key, value|
      if value.nil?
        ENV.delete(key)
      else
        ENV[key] = value
      end
    end
    OmniAuth.config.test_mode = @original_omniauth_test_mode
    OmniAuth.config.mock_auth[:entra_id] = nil
    Settings.reload!
  end

  test "existing staff user signs in via Entra OIDC with case-insensitive email and matching tenant" do
    enable_entra!
    mock_entra_auth(email: "TEST2@TEST.COM", tid: TENANT_ID)
    starting_count = User.count

    post user_entra_id_omniauth_authorize_path
    follow_redirect!

    assert_equal starting_count, User.count
    assert_redirected_to root_path
    follow_redirect!
    assert_response :success
    get pushes_path
    assert_response :success
  end

  test "preferred_username is accepted when it is a valid email" do
    enable_entra!
    mock_entra_auth(email: nil, preferred_username: "test2@test.com", tid: TENANT_ID)

    post user_entra_id_omniauth_authorize_path
    follow_redirect!

    assert_redirected_to root_path
    get pushes_path
    assert_response :success
  end

  test "unknown email is rejected without creating a user and does not loop" do
    enable_entra!
    mock_entra_auth(email: "unknown.staff@example.org", tid: TENANT_ID)
    starting_count = User.count

    post user_entra_id_omniauth_authorize_path
    follow_redirect!

    assert_equal starting_count, User.count
    assert_nil User.find_by(email: "unknown.staff@example.org")
    assert_redirected_to new_user_session_path(sso_error: "unauthorised")
    follow_redirect!
    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"
    assert_match(/not authorised for Comtek PassProtect/, response.body)
  end

  test "wrong tenant tid is rejected" do
    enable_entra!
    mock_entra_auth(email: @user.email, tid: "other-tenant")

    post user_entra_id_omniauth_authorize_path
    follow_redirect!

    assert_redirected_to new_user_session_path(sso_error: "tenant")
    follow_redirect!
    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    get pushes_path
    assert_redirected_to new_user_session_path
  end

  test "sign in auto-redirects to Entra when configured" do
    enable_entra!

    get new_user_session_path

    assert_response :success
    assert_select "form#entra-sso-form[action='#{user_entra_id_omniauth_authorize_path}'][method=post]"
    assert_select "form#entra-sso-form input[name=authenticity_token]"
    assert_select "input[name='user[email]']", count: 0
  end

  test "auto-redirect is skipped for local, logged_out, and sso_error query params" do
    enable_entra!

    get new_user_session_path(local: 1)
    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"
    assert_select "form[action='#{user_entra_id_omniauth_authorize_path}']"

    get new_user_session_path(logged_out: 1)
    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"

    get new_user_session_path(sso_error: "unauthorised")
    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"
  end

  test "auto-redirect is skipped when PASS_PROTECT_ENTRA_AUTO_REDIRECT is false" do
    enable_entra!
    ENV["PASS_PROTECT_ENTRA_AUTO_REDIRECT"] = "false"

    get new_user_session_path

    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"
    assert_select "form[action='#{user_entra_id_omniauth_authorize_path}']"
  end

  test "local login is unchanged when Entra env vars are unset" do
    disable_entra!

    get new_user_session_path

    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"
    assert_select "form[action='#{user_entra_id_omniauth_authorize_path}']", count: 0
    assert_no_match(/Sign in with Microsoft 365/, response.body)
  end

  test "anonymous secret retrieval stays public when Entra auto-redirect is enabled" do
    enable_entra!
    push = pushes(:test_push)

    get "/p/#{push.url_token}/r"
    assert_response :success
    assert_no_match(/login\.microsoftonline\.com/, response.body)
    assert_select "form#entra-sso-form", count: 0

    get "/p/#{push.url_token}"
    assert_includes [200, 302], response.status
    if response.redirect?
      follow_redirect!
    end
    assert_response :success
    assert_no_match(/Sign in with Microsoft 365/, response.body)
    assert_select "form#entra-sso-form", count: 0
  end

  test "legacy file and url retrieval redirects stay public" do
    enable_entra!
    push = pushes(:test_push)

    get "/f/#{push.url_token}"
    assert_redirected_to "/p/#{push.url_token}"

    get "/r/#{push.url_token}"
    assert_redirected_to "/p/#{push.url_token}"
  end

  test "health check stays public" do
    enable_entra!

    get "/up"
    assert_response :success
  end

  test "Entra sign-in bypasses the local TOTP challenge" do
    enable_entra!
    @user.update!(
      otp_required_for_login: true,
      otp_secret: "JBSWY3DPEHPK3PXP",
      otp_backup_code_digests: [],
      last_otp_timestep: nil
    )
    mock_entra_auth(email: @user.email, tid: TENANT_ID)

    post user_entra_id_omniauth_authorize_path
    follow_redirect!

    assert_redirected_to root_path
    follow_redirect!
    assert_response :success
    assert_no_match(/Two-factor authentication/, response.body)
  end

  test "local password sign-in still challenges TOTP when enabled" do
    enable_entra!
    @user.update!(
      otp_required_for_login: true,
      otp_secret: "JBSWY3DPEHPK3PXP",
      otp_backup_code_digests: [],
      last_otp_timestep: nil
    )

    post user_session_path, params: {user: {email: @user.email, password: "password12345"}}

    assert_response :unprocessable_content
    assert_select "input#otp_attempt"
  end

  test "sign out lands on the logged_out sign-in page so Entra does not loop" do
    enable_entra!
    sign_in @user

    delete destroy_user_session_path

    assert_redirected_to new_user_session_path(logged_out: 1)
    follow_redirect!
    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"
  end

  test "OmniAuth failure redirects to sign in with sso_error and does not loop" do
    enable_entra!
    OmniAuth.config.mock_auth[:entra_id] = :invalid_credentials

    post user_entra_id_omniauth_authorize_path
    follow_redirect!

    assert_redirected_to %r{/users/sign_in\?sso_error=}
    follow_redirect!
    assert_response :success
    assert_select "form#entra-sso-form", count: 0
    assert_select "input[name='user[email]']"
  end

  test "stored location is preserved after Entra sign-in" do
    enable_entra!
    mock_entra_auth(email: @user.email, tid: TENANT_ID)

    get pushes_path
    assert_redirected_to new_user_session_path

    post user_entra_id_omniauth_authorize_path
    follow_redirect!

    assert_redirected_to pushes_path
  end

  private

  def enable_entra!
    ENV["PASS_PROTECT_ENTRA_TENANT_ID"] = TENANT_ID
    ENV["PASS_PROTECT_ENTRA_CLIENT_ID"] = CLIENT_ID
    ENV["PASS_PROTECT_ENTRA_CLIENT_SECRET"] = CLIENT_SECRET
    ENV.delete("PASS_PROTECT_ENTRA_AUTO_REDIRECT")
  end

  def disable_entra!
    ENV.delete("PASS_PROTECT_ENTRA_TENANT_ID")
    ENV.delete("PASS_PROTECT_ENTRA_CLIENT_ID")
    ENV.delete("PASS_PROTECT_ENTRA_CLIENT_SECRET")
    ENV.delete("PASS_PROTECT_ENTRA_AUTO_REDIRECT")
  end

  def mock_entra_auth(email:, tid:, preferred_username: nil)
    OmniAuth.config.mock_auth[:entra_id] = OmniAuth::AuthHash.new(
      provider: "entra_id",
      uid: "entra-user-1",
      info: {email: email},
      extra: {
        raw_info: {
          email: email,
          preferred_username: preferred_username || email,
          tid: tid
        }
      }
    )
  end
end
