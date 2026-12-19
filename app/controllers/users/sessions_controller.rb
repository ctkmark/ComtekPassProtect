# frozen_string_literal: true

class Users::SessionsController < Devise::SessionsController
  include Devise::Controllers::Rememberable

  # Same budget as the per-account password throttle (Rack::Attack "logins/email").
  OTP_ATTEMPT_LIMIT = 5
  OTP_ATTEMPT_WINDOW = 20.seconds

  layout "login"

  before_action :prevent_login_form_caching, only: [:new, :create]
  before_action :prepare_entra_id_sign_in, only: [:new]

  # Prepend so this runs before Devise::SessionsController#create (warden.authenticate! would
  # otherwise sign in with password only and bypass the OTP step).
  # Register the format reject last so it runs first (prepended callbacks run in reverse order).
  # Sign-out is omitted: the header logout form is a Turbo submission, whose
  # format is turbo_stream rather than html.
  prepend_before_action :authenticate_with_two_factor, only: [:create]
  prepend_before_action :reject_when_logins_disabled, only: [:new, :create]
  prepend_before_action :reject_non_html_format, only: [:new, :create]
  prepend_before_action :verify_authenticity_token

  # before_action :configure_sign_in_params, only: [:create]

  # GET /resource/sign_in
  def new
    if @entra_auto_redirect
      render :entra_redirect
    else
      super
    end
  end

  # POST /resource/sign_in
  # def create
  #   super
  # end

  # DELETE /resource/sign_out
  # def destroy
  #   super
  # end

  def authenticate_with_two_factor
    if sign_in_params[:email].present?
      self.resource = resource_class.find_for_database_authentication(
        email: sign_in_params[:email]
      )
      clear_otp_user_from_session
      start_two_factor_if_required if resource&.otp_required_for_login?
    elsif session[:otp_user_id].present?
      complete_two_factor_sign_in
    end
  end

  def start_two_factor_if_required
    return unless resource.valid_password?(sign_in_params[:password])

    session[:remember_me] = Devise::TRUE_VALUES.include?(sign_in_params[:remember_me])
    session[:otp_user_id] = resource.id
    render :otp, status: :unprocessable_content
  end

  def complete_two_factor_sign_in
    self.resource = resource_class.find_by(id: session[:otp_user_id])
    unless resource
      clear_otp_user_from_session
      redirect_to new_user_session_path, alert: _("Session expired. Please sign in again.")
      return
    end

    # Checked before verify so a guess over the limit is not tested against the code.
    # The counter lives in the cache, keyed only by user id, so a new source address
    # or another password submission does not grant a fresh budget.
    if otp_attempt_limit_exceeded?(resource)
      Pwpush::Metrics.increment(
        :authentication_events,
        labels: {event: "mfa_rate_limited", mfa: true}
      )
      head :too_many_requests
      return
    end

    if resource.verify_and_consume_otp!(params[:otp_attempt])
      want_remember_me = session.delete(:remember_me)
      clear_otp_user_from_session
      remember_me(resource) if want_remember_me
      set_flash_message!(:notice, :signed_in)
      sign_in(resource, event: :authentication)
      respond_with resource, location: after_sign_in_path_for(resource)
    else
      Pwpush::Metrics.increment(
        :authentication_events,
        labels: {event: "mfa_failure", mfa: true}
      )
      flash.now[:alert] = _("Incorrect verification code.")
      render :otp, status: :unprocessable_content
    end
  end

  def clear_otp_user_from_session
    session.delete(:otp_user_id)
    session.delete(:remember_me)
  end

  # Let Devise/Warden perform the session and cookie cleanup exactly once.
  # A manual reset here can invalidate a CSRF token on the redirected page.
  def reject_when_logins_disabled
    return unless Settings.disable_logins

    head :not_found
  end

  def after_sign_out_path_for(resource_or_scope)
    if Pwpush::EntraId.auto_redirect?
      new_user_session_path(logged_out: 1)
    else
      super
    end
  end

  # Format suffixes are not routed. This rejects Accept: application/json (and
  # other non-HTML formats) on the unsuffixed path before password or OTP checks.
  def reject_non_html_format
    head :not_acceptable unless request.format.html?
  end

  private

  # A browser must never reuse the CSRF-protected sign-in or OTP form from
  # before a logout or session rotation.
  def prevent_login_form_caching
    response.headers["Cache-Control"] = "no-store, private"
    response.headers["Pragma"] = "no-cache"
  end

  def prepare_entra_id_sign_in
    @entra_id_configured = Pwpush::EntraId.configured?
    @entra_auto_redirect = Pwpush::EntraId.auto_redirect? && !Pwpush::EntraId.skip_auto_redirect?(params)
    apply_entra_sso_error_flash
  end

  def apply_entra_sso_error_flash
    return if params[:sso_error].blank?
    return if flash[:alert].present?

    flash.now[:alert] = entra_sso_error_message(params[:sso_error])
  end

  def entra_sso_error_message(code)
    case code.to_s
    when "unauthorised"
      _("This Microsoft 365 account is not authorised for Comtek PassProtect. Ask an administrator to create a staff account with the same email address.")
    when "tenant"
      _("Microsoft 365 sign-in was rejected because the account is not in the Comtek tenant.")
    when "inactive"
      _("This staff account is locked or inactive and cannot sign in.")
    else
      _("Microsoft 365 sign-in failed. Try again or use local sign-in.")
    end
  end

  def otp_attempt_limit_exceeded?(user)
    count = Rails.cache.increment(
      "otp-sign-in:#{user.id}",
      1,
      expires_in: OTP_ATTEMPT_WINDOW
    )
    count.present? && count > OTP_ATTEMPT_LIMIT
  end

  # protected

  # If you have extra params to permit, append them to the sanitizer.
  # def configure_sign_in_params
  #   devise_parameter_sanitizer.permit(:sign_in, keys: [:attribute])
  # end
end
