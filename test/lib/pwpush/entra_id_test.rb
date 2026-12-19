# frozen_string_literal: true

require "test_helper"

class Pwpush::EntraIdTest < ActiveSupport::TestCase
  setup do
    @original_env = {
      "PASS_PROTECT_ENTRA_TENANT_ID" => ENV["PASS_PROTECT_ENTRA_TENANT_ID"],
      "PASS_PROTECT_ENTRA_CLIENT_ID" => ENV["PASS_PROTECT_ENTRA_CLIENT_ID"],
      "PASS_PROTECT_ENTRA_CLIENT_SECRET" => ENV["PASS_PROTECT_ENTRA_CLIENT_SECRET"],
      "PASS_PROTECT_ENTRA_AUTO_REDIRECT" => ENV["PASS_PROTECT_ENTRA_AUTO_REDIRECT"]
    }
  end

  teardown do
    @original_env.each do |key, value|
      if value.nil?
        ENV.delete(key)
      else
        ENV[key] = value
      end
    end
  end

  test "configured only when tenant, client id, and client secret are present" do
    ENV.delete("PASS_PROTECT_ENTRA_TENANT_ID")
    ENV.delete("PASS_PROTECT_ENTRA_CLIENT_ID")
    ENV.delete("PASS_PROTECT_ENTRA_CLIENT_SECRET")
    assert_not Pwpush::EntraId.configured?

    ENV["PASS_PROTECT_ENTRA_TENANT_ID"] = "tenant-one"
    ENV["PASS_PROTECT_ENTRA_CLIENT_ID"] = "client-one"
    assert_not Pwpush::EntraId.configured?

    ENV["PASS_PROTECT_ENTRA_CLIENT_SECRET"] = "secret-one"
    assert Pwpush::EntraId.configured?
  end

  test "auto redirect defaults to true when configured and can be disabled" do
    ENV["PASS_PROTECT_ENTRA_TENANT_ID"] = "tenant-one"
    ENV["PASS_PROTECT_ENTRA_CLIENT_ID"] = "client-one"
    ENV["PASS_PROTECT_ENTRA_CLIENT_SECRET"] = "secret-one"
    ENV.delete("PASS_PROTECT_ENTRA_AUTO_REDIRECT")
    assert Pwpush::EntraId.auto_redirect?

    ENV["PASS_PROTECT_ENTRA_AUTO_REDIRECT"] = "false"
    assert_not Pwpush::EntraId.auto_redirect?
  end

  test "verified email prefers email claim then preferred_username when it is an email" do
    auth = OmniAuth::AuthHash.new(
      info: {},
      extra: {raw_info: {email: "Staff.User@Example.ORG", preferred_username: "ignored@example.org"}}
    )
    assert_equal "Staff.User@Example.ORG", Pwpush::EntraId.verified_email(auth)

    auth = OmniAuth::AuthHash.new(
      info: {},
      extra: {raw_info: {preferred_username: "staff.user@example.org"}}
    )
    assert_equal "staff.user@example.org", Pwpush::EntraId.verified_email(auth)

    auth = OmniAuth::AuthHash.new(
      info: {},
      extra: {raw_info: {preferred_username: "not-an-email"}}
    )
    assert_nil Pwpush::EntraId.verified_email(auth)
  end

  test "find_staff_user matches existing accounts case-insensitively" do
    user = users(:two)
    found = Pwpush::EntraId.find_staff_user("TEST2@TEST.COM")
    assert_equal user.id, found.id
    assert_nil Pwpush::EntraId.find_staff_user("missing@example.org")
  end

  test "tenant_matches requires the tid claim to equal the configured tenant" do
    ENV["PASS_PROTECT_ENTRA_TENANT_ID"] = "tenant-one"
    matching = OmniAuth::AuthHash.new(extra: {raw_info: {tid: "TENANT-ONE"}})
    other = OmniAuth::AuthHash.new(extra: {raw_info: {tid: "tenant-two"}})

    assert Pwpush::EntraId.tenant_matches?(matching)
    assert_not Pwpush::EntraId.tenant_matches?(other)
  end
end
