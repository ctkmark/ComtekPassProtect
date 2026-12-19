# frozen_string_literal: true

module Pwpush
  # Optional Microsoft Entra ID (OIDC) staff sign-in for Comtek PassProtect.
  # Enabled only when tenant, client ID, and client secret env vars are all present.
  module EntraId
    PROVIDER = :entra_id
    EMAIL_CLAIM_KEYS = %w[email preferred_username].freeze
    AUTO_REDIRECT_BYPASS_PARAMS = %w[local logged_out sso_error].freeze

    module_function

    def configured?
      tenant_id.present? && client_id.present? && client_secret.present?
    end

    def auto_redirect?
      configured? && ENV.fetch("PASS_PROTECT_ENTRA_AUTO_REDIRECT", "true").to_s.strip.downcase != "false"
    end

    def tenant_id
      ENV["PASS_PROTECT_ENTRA_TENANT_ID"].to_s.strip
    end

    def client_id
      ENV["PASS_PROTECT_ENTRA_CLIENT_ID"].to_s.strip
    end

    def client_secret
      ENV["PASS_PROTECT_ENTRA_CLIENT_SECRET"].to_s.strip
    end

    def issuer
      "https://login.microsoftonline.com/#{tenant_id}/v2.0"
    end

    def discovery_url
      "#{issuer}/.well-known/openid-configuration"
    end

    def redirect_uri
      "#{application_base_url}/users/auth/entra_id/callback"
    end

    def application_base_url
      override = Settings.override_base_url.to_s.strip.chomp("/")
      return override if override.present?

      protocol = Settings.host_protocol.presence || "https"
      host = Settings.host_domain.presence || "localhost"
      "#{protocol}://#{host}"
    end

    def omniauth_options
      {
        name: PROVIDER,
        scope: %i[openid profile email],
        response_type: :code,
        discovery: true,
        issuer: configured? ? issuer : "https://login.microsoftonline.com/common/v2.0",
        send_nonce: true,
        pkce: true,
        client_auth_method: :secret,
        client_options: {
          identifier: client_id.presence || "unconfigured",
          secret: client_secret.presence || "unconfigured",
          redirect_uri: redirect_uri,
          scheme: "https",
          host: "login.microsoftonline.com",
          port: 443
        },
        setup: method(:configure_strategy!)
      }
    end

    def configure_strategy!(env)
      strategy = env["omniauth.strategy"]
      options = strategy.options

      options[:scope] = %i[openid profile email]
      options[:response_type] = :code
      options[:discovery] = true
      options[:send_nonce] = true
      options[:pkce] = true
      options.delete(:prompt)
      options[:extra_authorize_params]&.delete(:prompt)
      options[:extra_authorize_params]&.delete("prompt")

      if configured?
        options[:issuer] = issuer
        options[:client_options][:identifier] = client_id
        options[:client_options][:secret] = client_secret
        options[:client_options][:redirect_uri] = redirect_uri
      else
        options[:issuer] = "https://login.microsoftonline.com/common/v2.0"
        options[:client_options][:identifier] = "unconfigured"
        options[:client_options][:secret] = "unconfigured"
      end
    end

    def skip_auto_redirect?(params)
      AUTO_REDIRECT_BYPASS_PARAMS.any? { |key| params[key].present? }
    end

    def tenant_matches?(auth)
      tid = claim(auth, "tid").to_s.strip
      tid.present? && tenant_id.present? && tid.casecmp?(tenant_id)
    end

    def verified_email(auth)
      EMAIL_CLAIM_KEYS.each do |key|
        candidate = claim(auth, key).to_s.strip
        return candidate if valid_email?(candidate)
      end

      info_email = auth_info(auth, :email).to_s.strip
      return info_email if valid_email?(info_email)

      nil
    end

    def find_staff_user(email)
      return if email.blank?

      User.find_by("LOWER(email) = ?", email.downcase)
    end

    def staff_user_allowed?(user)
      return false if user.blank?
      return false if user.respond_to?(:active_for_authentication?) && !user.active_for_authentication?
      return false if user.respond_to?(:locked_at) && user.locked_at.present?

      true
    end

    def valid_email?(value)
      value.present? && value.match?(URI::MailTo::EMAIL_REGEXP)
    end

    def claim(auth, key)
      raw = raw_info(auth)
      return if raw.blank?

      raw[key] || raw[key.to_sym] || raw[key.to_s]
    end

    def raw_info(auth)
      extra = auth.respond_to?(:extra) ? auth.extra : auth&.[]("extra") || auth&.[](:extra)
      return {} if extra.blank?

      raw = extra.respond_to?(:raw_info) ? extra.raw_info : extra["raw_info"] || extra[:raw_info]
      raw.presence || {}
    end

    def auth_info(auth, key)
      info = auth.respond_to?(:info) ? auth.info : auth&.[]("info") || auth&.[](:info)
      return if info.blank?

      info[key] || info[key.to_s]
    end
  end
end
