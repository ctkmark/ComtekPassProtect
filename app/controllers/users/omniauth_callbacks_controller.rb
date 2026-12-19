# frozen_string_literal: true

class Users::OmniauthCallbacksController < Devise::OmniauthCallbacksController
  layout "login"

  skip_before_action :enforce_mfa_if_required, raise: false

  def entra_id
    unless Pwpush::EntraId.configured?
      return deny_entra_sign_in("failed", _("Microsoft 365 sign-in is not configured."))
    end

    auth = request.env["omniauth.auth"]
    unless Pwpush::EntraId.tenant_matches?(auth)
      return deny_entra_sign_in("tenant", _("Microsoft 365 sign-in was rejected because the account is not in the Comtek tenant."))
    end

    email = Pwpush::EntraId.verified_email(auth)
    if email.blank?
      return deny_entra_sign_in("unauthorised", _("Microsoft 365 sign-in did not return a verified email address."))
    end

    user = Pwpush::EntraId.find_staff_user(email)
    if user.blank?
      return deny_entra_sign_in(
        "unauthorised",
        _("This Microsoft 365 account is not authorised for Comtek PassProtect. Ask an administrator to create a staff account with the same email address.")
      )
    end

    unless Pwpush::EntraId.staff_user_allowed?(user)
      return deny_entra_sign_in("inactive", _("This staff account is locked or inactive and cannot sign in."))
    end

    # Local TOTP is enforced only on password sign-in in Users::SessionsController.
    # Entra ID sign-in relies on Microsoft Conditional Access / MFA and does not
    # start the local OTP challenge. Break-glass password login still does.
    session[:authenticated_via_entra_id] = true
    set_flash_message(:notice, :success, kind: "Microsoft 365") if is_navigational_format?
    sign_in_and_redirect user, event: :authentication
  end

  def failure
    deny_entra_sign_in("failed", _("Microsoft 365 sign-in failed. Try again or use local sign-in."))
  end

  private

  def deny_entra_sign_in(error_code, message)
    redirect_to new_user_session_path(sso_error: error_code), alert: message
  end

  def after_omniauth_failure_path_for(_scope)
    new_user_session_path(sso_error: "failed")
  end
end
