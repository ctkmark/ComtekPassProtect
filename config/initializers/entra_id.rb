# frozen_string_literal: true

require Rails.root.join("lib/pwpush/entra_id")

# OmniAuth request-phase CSRF protection is provided by omniauth-rails_csrf_protection.
# The Entra ID strategy itself is registered from config/initializers/devise.rb.
