# frozen_string_literal: true

# Rack picks the client address from the RFC 7239 Forwarded header before
# X-Forwarded-For, and Traefik neither strips nor sets it, so a visitor could pick
# its own address (every limit below and request.ip). Behind the one proxy, only
# X-Forwarded-For can be trusted: the proxy appends the address it saw on the right.
::Rack::Request.forwarded_priority = [ :x_forwarded ]

class Rack::Attack
  self.enabled = Rails.env.production? || Rails.env.staging?

  # Rails.cache is a per-container file store unless CACHE_REDIS_URL is set, so
  # the counters get their own Redis-backed store, shared by every process.
  if enabled
    cache.store = ActiveSupport::Cache::RedisCacheStore.new(url: ENV["CACHE_REDIS_URL"].presence || ENV["REDIS_URL"])
  end

  class Request
    # "VERB route" of every form that guesses credentials or sends mail.
    AUTH_ATTEMPTS = Set[
      "POST /sessions", "POST /password_reset", "PATCH /password_reset", "PUT /password_reset",
      "POST /mfa/verify", "POST /api/v1/auth/login", "POST /api/v1/auth/refresh"
    ].freeze
    SIGNUPS_AND_MAIL = Set[
      "POST /registration", "POST /api/v1/auth/signup", "POST /invitations", "GET /email_confirmation/new"
    ].freeze
    # Never counted against the per-IP request limit.
    EXCLUDED_PATHS = %r{\A/(?:assets/|webhooks/|up\z)}
    JSON_PATHS = %r{\A/(?:api|mcp|oauth)(?:/|\z)}
    # https://www.cloudflare.com/ips/
    CLOUDFLARE_RANGES = %w[
      173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18
      190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13
      104.24.0.0/14 172.64.0.0/13 131.0.72.0/22
      2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32 2a06:98c0::/29 2c0f:f248::/32
    ].map { |range| IPAddr.new(range) }.freeze

    # The visitor's address. Behind Cloudflare the proxy only sees Cloudflare's edge, shared by many
    # visitors; the header naming the visitor is believed only when the request came from that edge.
    def ip
      @ip ||= begin
        address = IPAddr.new(super)
        if CLOUDFLARE_RANGES.any? { |range| range.include?(address) }
          address = IPAddr.new(get_header("HTTP_CF_CONNECTING_IP") || address.to_s)
        end
        # One IPv6 visitor usually holds a whole /64.
        (address.ipv6? ? address.mask(64) : address).to_s
      rescue IPAddr::Error
        super
      end
    end

    # Rack::Attack already squeezes slashes and drops a trailing one; a format
    # suffix (/sessions.json) still reaches the same action.
    def route_path
      @route_path ||= path.sub(/\.[^\/.]+\z/, "")
    end

    def json_response?
      route_path.match?(JSON_PATHS) || path.end_with?(".json")
    end

    def auth_attempt?
      AUTH_ATTEMPTS.include?(route_key)
    end

    def signup_or_mail?
      SIGNUPS_AND_MAIL.include?(route_key) || email_change?
    end

    def excluded?
      route_path.match?(EXCLUDED_PATHS)
    end

    # The account an attempt targets, hashed, so rotating IPs does not help.
    def auth_account
      return unless auth_attempt?

      if route_key == "POST /mfa/verify"
        # Rack::Attack sits after the session middleware, so the pending MFA user is readable here.
        id = session["mfa_user_id"]
        "mfa:#{Digest::SHA256.hexdigest(id.to_s)}" if id.present?
      else
        email = auth_params["email"]
        email = User.normalize_value_for(:email, email.scrub) if email.is_a?(String)
        # Anything but a string (email[]=x) still reaches a lookup, so it shares one bucket.
        "email:#{Digest::SHA256.hexdigest(email.is_a?(String) ? email : "non-string")}" if email.present?
      end
    end

    private

      def route_key
        "#{head? ? "GET" : request_method} #{route_path}"
      end

      def email_change?
        (patch? || put?) && route_path.match?(%r{\A/users/[^/]+\z}) &&
          auth_params["user"].then { |user| user.is_a?(Hash) && user["email"].present? }
      end

      def auth_params
        @auth_params ||= self.GET.merge(media_type.to_s.include?("json") ? json_body : self.POST)
      rescue StandardError
        {} # malformed input: Rails answers 400 itself
      end

      # Rack does not parse JSON bodies, Rails does: read the same body and put it back.
      def json_body
        data = JSON.parse(body.read)
        data.is_a?(Hash) ? data : {}
      ensure
        body.rewind
      end
  end

  # Throttle requests to the OAuth token endpoint
  throttle("oauth/token", limit: 10, period: 1.minute) do |request|
    request.ip if request.route_path == "/oauth/token"
  end

  # Throttle API requests per access token
  throttle("api/requests", limit: 100, period: 1.hour) do |request|
    if request.route_path.start_with?("/api/")
      # Extract access token from Authorization header
      auth_header = request.get_header("HTTP_AUTHORIZATION")
      if auth_header&.start_with?("Bearer ")
        token = auth_header.split(" ").last
        "api_token:#{Digest::SHA256.hexdigest(token)}"
      else
        # Fall back to IP-based limiting for unauthenticated requests
        "api_ip:#{request.ip}"
      end
    end
  end

  throttle("api/ip", limit: 200, period: 1.hour) do |request|
    request.ip if request.route_path.start_with?("/api/")
  end

  # Sign-in, password reset and MFA, shared with their API equivalents.
  throttle("auth/ip", limit: 10, period: 1.minute) do |request|
    request.ip if request.auth_attempt?
  end

  throttle("auth/account", limit: 20, period: 1.hour) do |request|
    request.auth_account
  end

  # Sign-up (and invite code attempts) and everything that sends mail.
  throttle("signup/ip", limit: 10, period: 1.hour) do |request|
    request.ip if request.signup_or_mail?
  end

  throttle("requests/ip", limit: 300, period: 1.minute) do |request|
    request.ip unless request.excluded?
  end

  # Block requests that appear to be malicious
  blocklist("block malicious requests") do |request|
    # Block requests with suspicious user agents
    suspicious_user_agents = [
      /sqlmap/i,
      /nmap/i,
      /nikto/i,
      /masscan/i
    ]

    user_agent = request.user_agent
    suspicious_user_agents.any? { |pattern| user_agent =~ pattern } if user_agent
  end

  TOO_MANY_REQUESTS_PAGE = Rails.public_path.join("429.html").read.freeze

  # Configure response for throttled requests
  self.throttled_responder = lambda do |request|
    match = request.env["rack.attack.match_data"]
    # Windows are fixed and aligned to the epoch, so the wait is what is left of the current one.
    headers = { "Retry-After" => (match[:period] - (match[:epoch_time] % match[:period])).to_s }

    if request.json_response?
      [ 429, headers.merge("Content-Type" => "application/json"), [ { error: "Rate limit exceeded. Try again later." }.to_json ] ]
    else
      [ 429, headers.merge("Content-Type" => "text/html; charset=utf-8"), [ TOO_MANY_REQUESTS_PAGE ] ]
    end
  end

  # Configure response for blocked requests
  self.blocklisted_responder = lambda do |request|
    [
      403, # status
      { "Content-Type" => "application/json" },
      [ { error: "Request blocked." }.to_json ]
    ]
  end
end
