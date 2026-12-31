# frozen_string_literal: true

require "test_helper"

class RackAttackTest < ActionDispatch::IntegrationTest
  # One reverse proxy (Traefik) in front of the app: it is the TCP peer and puts the visitor it saw last in
  # X-Forwarded-For. Whatever the visitor sent itself stays to the left, and other headers are passed untouched.
  PROXY = "172.18.0.2"
  VISITOR = "203.0.113.10"

  # Throttle windows are fixed and aligned to the epoch: this instant is 20s into a minute and into an hour.
  WINDOW_START = Time.at(1_800_000_020)

  MINUTE_FORMS = {
    "sign-in" => [ :post, "/sessions", { email: "nobody@example.com", password: "x" } ],
    "password reset request" => [ :post, "/password_reset", { email: "nobody@example.com" } ],
    "password reset submission" => [ :patch, "/password_reset", { token: "x", user: { password: "x" } } ],
    "MFA verification" => [ :post, "/mfa/verify", { code: "123456" } ],
    "API login" => [ :post, "/api/v1/auth/login", { email: "nobody@example.com", password: "x" } ],
    "API refresh" => [ :post, "/api/v1/auth/refresh", { refresh_token: "x", device: { device_id: "d" } } ]
  }.freeze

  HOURLY_FORMS = {
    "sign-up" => [ :post, "/registration", { user: { email: "nobody@example.com", password: "x", invite_code: "x" } } ],
    "API sign-up" => [ :post, "/api/v1/auth/signup", { user: { email: "nobody@example.com", password: "x" } } ],
    "invitation sending" => [ :post, "/invitations", { invitation: { email: "nobody@example.com", role: "member" } } ],
    "e-mail confirmation" => [ :get, "/email_confirmation/new", { token: "x" } ],
    "e-mail change" => [ :patch, "/users/00000000-0000-0000-0000-000000000000", { user: { email: "nobody@example.com" } } ]
  }.freeze

  setup do
    @enabled_at_boot = Rack::Attack.enabled
    @original_store = Rack::Attack.cache.store
    Rack::Attack.enabled = true
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    travel_to WINDOW_START
  end

  teardown do
    Rack::Attack.enabled = @enabled_at_boot
    Rack::Attack.cache.store = @original_store
  end

  test "rack attack is configured" do
    # Verify Rack::Attack is enabled in middleware stack
    middleware_classes = Rails.application.middleware.map(&:klass)
    assert_includes middleware_classes, Rack::Attack, "Rack::Attack should be in middleware stack"
  end

  test "oauth token endpoint has rate limiting configured" do
    # Test that the throttle is configured (we don't need to trigger it)
    throttles = Rack::Attack.throttles.keys
    assert_includes throttles, "oauth/token", "OAuth token endpoint should have rate limiting"
  end

  test "api requests have rate limiting configured" do
    # Test that API rate limiting is configured
    throttles = Rack::Attack.throttles.keys
    assert_includes throttles, "api/requests", "API requests should have rate limiting"
  end

  test "rack attack is off at boot outside production and staging" do
    assert_equal Rails.env.production? || Rails.env.staging?, @enabled_at_boot

    Rack::Attack.enabled = @enabled_at_boot
    30.times { via_proxy(:post, "/sessions", params: { email: "nobody@example.com", password: "x" }) }

    assert_not_equal 429, response.status
  end

  # --- Per-IP limits on forms -----------------------------------------------------------------

  MINUTE_FORMS.each do |name, (verb, path, params)|
    test "#{name} is refused after 10 attempts a minute from one IP" do
      10.times do
        via_proxy(verb, path, params: params)
        assert_not_equal 429, response.status
      end

      via_proxy(verb, path, params: params)
      assert_throttled retry_after: 40, json: path.start_with?("/api/")

      travel 40.seconds
      via_proxy(verb, path, params: params)
      assert_not_equal 429, response.status
    end
  end

  HOURLY_FORMS.each do |name, (verb, path, params)|
    test "#{name} is refused after 10 attempts an hour from one IP" do
      10.times do
        via_proxy(verb, path, params: params)
        assert_not_equal 429, response.status
      end

      via_proxy(verb, path, params: params)
      assert_throttled retry_after: 3580, json: path.start_with?("/api/")

      travel 3580.seconds
      via_proxy(verb, path, params: params)
      assert_not_equal 429, response.status
    end
  end

  test "sign-in, password reset and MFA share the per-IP limit" do
    4.times { via_proxy(:post, "/sessions", params: { email: "nobody@example.com", password: "x" }) }
    4.times { via_proxy(:post, "/password_reset", params: { email: "nobody@example.com" }) }
    2.times { via_proxy(:post, "/mfa/verify", params: { code: "123456" }) }
    assert_not_equal 429, response.status

    via_proxy(:post, "/api/v1/auth/login", params: { email: "nobody@example.com", password: "x" })
    assert_throttled retry_after: 40, json: true
  end

  test "different visitors behind the proxy do not share a limit" do
    30.times do |i|
      via_proxy(:post, "/sessions", ip: "198.51.100.#{i + 1}", params: { email: "nobody#{i}@example.com", password: "x" })
      assert_not_equal 429, response.status
    end
  end

  # --- Per-account limit ----------------------------------------------------------------------

  test "sign-in is refused after 20 attempts an hour on one account whatever the IP" do
    spellings = [ "bob@bobdylan.com", " Bob@BobDylan.com", "BOB@BOBDYLAN.COM " ]

    20.times do |i|
      via_proxy(:post, "/sessions", ip: "198.51.100.#{i + 1}", params: { email: spellings[i % 3], password: "x" })
      assert_not_equal 429, response.status
    end

    via_proxy(:post, "/sessions", ip: "198.51.100.200", params: { email: "bob@bobdylan.com", password: "x" })
    assert_throttled retry_after: 3580

    via_proxy(:post, "/sessions", ip: "198.51.100.201", params: { email: "someone.else@example.com", password: "x" })
    assert_not_equal 429, response.status
  end

  test "password reset requests are refused after 20 an hour on one account whatever the IP" do
    20.times { |i| via_proxy(:post, "/password_reset", ip: "198.51.100.#{i + 1}", params: { email: "bob@bobdylan.com" }) }
    assert_not_equal 429, response.status

    via_proxy(:post, "/password_reset", ip: "198.51.100.200", params: { email: " BOB@bobdylan.com" })
    assert_throttled retry_after: 3580
  end

  test "MFA verification is refused after 20 attempts an hour on the pending user whatever the IP" do
    user = users(:family_member)
    user.setup_mfa!
    user.enable_mfa!
    via_proxy(:post, "/sessions", ip: "198.51.100.1", params: { email: user.email, password: user_password_test })
    assert_redirected_to verify_mfa_path

    20.times do |i|
      via_proxy(:post, "/mfa/verify", ip: "198.51.100.#{i + 2}", params: { code: "000000" })
      assert_response :unprocessable_entity
    end

    totp = ROTP::TOTP.new(user.otp_secret, issuer: "Kuria")
    via_proxy(:post, "/mfa/verify", ip: "198.51.100.200", params: { code: totp.now })
    assert_throttled retry_after: 3580
  end

  test "MFA verification without a pending user has no account limit" do
    25.times do |i|
      via_proxy(:post, "/mfa/verify", ip: "198.51.100.#{i + 1}", params: { code: "000000" })
      assert_not_equal 429, response.status
    end
  end

  test "API login is refused after 20 attempts an hour on one account with a JSON body whatever the IP" do
    20.times do |i|
      via_proxy(:post, "/api/v1/auth/login", ip: "198.51.100.#{i + 1}", as: :json,
                params: { email: i.even? ? "bob@bobdylan.com" : " BOB@bobdylan.com", password: "x" })
      assert_response :unauthorized
    end

    via_proxy(:post, "/api/v1/auth/login", ip: "198.51.100.200", as: :json, params: { email: "bob@bobdylan.com", password: "x" })
    assert_throttled retry_after: 3580, json: true
  end

  test "account limit also reads a body sent with another JSON content type" do
    20.times do |i|
      via_proxy(:post, "/api/v1/auth/login", ip: "198.51.100.#{i + 1}", headers: { "CONTENT_TYPE" => "text/x-json" },
                params: { email: "bob@bobdylan.com", password: "x" }.to_json)
    end

    via_proxy(:post, "/api/v1/auth/login", ip: "198.51.100.200", as: :json, params: { email: "bob@bobdylan.com", password: "x" })
    assert_throttled retry_after: 3580, json: true
  end

  test "account limit reads the e-mail from the query string too" do
    20.times do |i|
      via_proxy(:post, "/sessions?email=bob@bobdylan.com", ip: "198.51.100.#{i + 1}", params: { password: "x" })
    end

    via_proxy(:post, "/sessions", ip: "198.51.100.200", params: { email: "bob@bobdylan.com", password: "x" })
    assert_throttled retry_after: 3580
  end

  test "a JSON login still reaches the app with its body intact" do
    user = users(:family_admin)
    user.mobile_devices.destroy_all

    via_proxy(:post, "/api/v1/auth/login", as: :json, params: {
      email: user.email, password: user_password_test,
      device: { device_id: "d1", device_name: "Phone", device_type: "ios", os_version: "17", app_version: "1" }
    })

    assert_response :success
    assert response.parsed_body["access_token"].present?
  end

  test "malformed JSON bodies get the app's 400, not a 500" do
    # The developer error page cannot render a request whose params do not parse; use the public one.
    env_config = Rails.application.env_config
    original = env_config["action_dispatch.show_detailed_exceptions"]
    env_config["action_dispatch.show_detailed_exceptions"] = false

    [ "{not json", "", "[1, 2]", "\"text\"", "null", "{\"email\": " ].each do |body|
      via_proxy(:post, "/api/v1/auth/login", headers: { "CONTENT_TYPE" => "application/json" }, params: body)
      assert_includes [ 400, 401 ], response.status, "body #{body.inspect} answered #{response.status}"
    end
  ensure
    env_config["action_dispatch.show_detailed_exceptions"] = original
  end

  test "param shapes that are not plain strings do not crash and share one account bucket" do
    shapes = [
      "email[]=a@example.com&password=x", "email[]=&password=x", "email[a]=b&password=x", "email[a][b][]=c&password=x",
      "email=%FF%FE&password=x", "email[]=a@example.com&email[]=b@example.com&password=x", "password=x", "email=&password=x"
    ]

    shapes.each_with_index do |body, i|
      via_proxy(:post, "/sessions", ip: "198.51.100.#{i + 1}", params: body)
      assert_operator response.status, :<, 500, "#{body} answered #{response.status}"
    end

    # email[]=... still reaches a lookup, so varying it must not slip past the account limit.
    Rack::Attack.cache.store.clear
    20.times { |i| via_proxy(:post, "/sessions", ip: "198.51.100.#{i + 1}", params: "email[]=junk#{i}&email[]=bob@bobdylan.com&password=x") }
    via_proxy(:post, "/sessions", ip: "198.51.100.250", params: "email[]=junk&email[]=bob@bobdylan.com&password=x")
    assert_throttled retry_after: 3580
  end

  test "params nested too deep do not crash" do
    via_proxy(:post, "/sessions", params: "email#{"[a]" * 200}=x&password=x")
    assert_operator response.status, :<, 500
  end

  test "cache keys hold no raw e-mail or token" do
    via_proxy(:post, "/sessions", params: { email: "bob@bobdylan.com", password: "x" })
    via_proxy(:get, "/api/v1/accounts", headers: { "Authorization" => "Bearer secrettoken123" })

    keys = Rack::Attack.cache.store.instance_variable_get(:@data).keys
    assert keys.any? { |key| key.include?("email:") }
    assert keys.any? { |key| key.include?("api_token:") }
    assert keys.none? { |key| key.include?("bobdylan") || key.include?("secrettoken") }
  end

  # --- Client IP ------------------------------------------------------------------------------

  test "a forged X-Forwarded-For on the left does not evade the limit" do
    10.times { |i| via_proxy(:post, "/sessions", forged: "198.51.100.#{i + 1}", params: { email: "n#{i}@example.com", password: "x" }) }
    assert_not_equal 429, response.status

    via_proxy(:post, "/sessions", forged: "198.51.100.99, 192.0.2.7", params: { email: "n@example.com", password: "x" })
    assert_throttled retry_after: 40
  end

  test "Forwarded, X-Real-IP and Client-IP sent by the visitor do not evade the limit" do
    [
      ->(i) { { "Forwarded" => "for=198.51.100.#{i + 1}" } },
      ->(i) { { "Forwarded" => "for=\"198.51.100.#{i + 1}:4711\";proto=https" } },
      ->(i) { { "X-Real-IP" => "198.51.100.#{i + 1}" } },
      ->(i) { { "Client-IP" => "198.51.100.#{i + 1}" } }
    ].each do |forge|
      Rack::Attack.cache.store.clear

      10.times { |i| via_proxy(:post, "/sessions", headers: forge.call(i), params: { email: "n#{i}@example.com", password: "x" }) }
      assert_not_equal 429, response.status

      via_proxy(:post, "/sessions", headers: forge.call(99), params: { email: "n@example.com", password: "x" })
      assert_throttled retry_after: 40
    end
  end

  test "without a proxy forged headers are ignored and the socket address counts" do
    forgeries = ->(i) { { "X-Forwarded-For" => "198.51.100.#{i + 1}", "Forwarded" => "for=198.51.100.#{i + 1}", "X-Real-IP" => "198.51.100.#{i + 1}" } }

    10.times do |i|
      post "/sessions", headers: forgeries.call(i), env: { "REMOTE_ADDR" => VISITOR }, params: { email: "n#{i}@example.com", password: "x" }
    end

    post "/sessions", headers: forgeries.call(99), env: { "REMOTE_ADDR" => VISITOR }, params: { email: "n@example.com", password: "x" }
    assert_throttled retry_after: 40
  end

  test "visitors behind the same Cloudflare edge do not share a limit, and one visitor keeps theirs across edges" do
    10.times do |i|
      via_proxy(:post, "/sessions", ip: "172.64.0.#{i + 1}", headers: { "CF-Connecting-IP" => VISITOR }, params: { email: "n#{i}@example.com", password: "x" })
      assert_not_equal 429, response.status
    end

    via_proxy(:post, "/sessions", ip: "172.64.0.1", headers: { "CF-Connecting-IP" => "203.0.113.99" }, params: { email: "n@example.com", password: "x" })
    assert_not_equal 429, response.status

    via_proxy(:post, "/sessions", ip: "172.64.0.99", headers: { "CF-Connecting-IP" => VISITOR }, params: { email: "n@example.com", password: "x" })
    assert_throttled retry_after: 40
  end

  test "CF-Connecting-IP is ignored when the request did not come from Cloudflare" do
    10.times { |i| via_proxy(:post, "/sessions", headers: { "CF-Connecting-IP" => "198.51.100.#{i + 1}" }, params: { email: "n#{i}@example.com", password: "x" }) }
    assert_not_equal 429, response.status

    via_proxy(:post, "/sessions", headers: { "CF-Connecting-IP" => "198.51.100.99" }, params: { email: "n@example.com", password: "x" })
    assert_throttled retry_after: 40
  end

  test "a malformed CF-Connecting-IP falls back to the edge address" do
    11.times { |i| via_proxy(:post, "/sessions", ip: "172.64.0.1", headers: { "CF-Connecting-IP" => "junk#{i}" }, params: { email: "n#{i}@example.com", password: "x" }) }
    assert_throttled retry_after: 40
  end

  test "addresses in one IPv6 /64 share a limit" do
    11.times { |i| via_proxy(:post, "/sessions", ip: "2001:db8:1:2::#{i + 1}", params: { email: "n#{i}@example.com", password: "x" }) }
    assert_throttled retry_after: 40

    via_proxy(:post, "/sessions", ip: "2001:db8:1:3::1", params: { email: "n@example.com", password: "x" })
    assert_not_equal 429, response.status
  end

  # --- Request limit and exclusions -----------------------------------------------------------

  test "a normal sequence of page loads is not throttled" do
    sign_in users(:family_admin)

    60.times do
      get "/sessions/new"
      get "/registration/new"
      get "/"
      assert_not_equal 429, response.status
    end
  end

  test "every other request is refused after 300 a minute from one IP, HTML for browsers" do
    300.times { via_proxy(:get, "/sessions/new") }
    assert_response :success

    via_proxy(:get, "/sessions/new")
    assert_throttled retry_after: 40

    travel 40.seconds
    via_proxy(:get, "/sessions/new")
    assert_response :success
  end

  test "the MCP endpoint is limited per IP and answers JSON" do
    300.times { via_proxy(:post, "/mcp", as: :json, params: {}) }
    assert_not_equal 429, response.status

    via_proxy(:post, "/mcp", as: :json, params: {})
    assert_throttled retry_after: 40, json: true
  end

  test "static assets, the health check and provider webhooks are never throttled nor counted" do
    110.times do
      via_proxy(:get, "/up")
      assert_response :success
      via_proxy(:get, "/assets/missing.css")
      assert_not_equal 429, response.status
      via_proxy(:get, "/webhooks/plaid")
      assert_not_equal 429, response.status
    end

    via_proxy(:get, "/sessions/new")
    assert_response :success
  end

  # --- Paths that still route -----------------------------------------------------------------

  test "trailing slashes, repeated slashes and format suffixes do not bypass a limit" do
    paths = [ "/password_reset", "/password_reset/", "//password_reset", "/password_reset.json", "/password_reset.html", "/password_reset.json/", "/password_reset", "/password_reset/", "/password_reset.json", "/password_reset" ]
    paths.each { |path| via_proxy(:post, path, params: { email: "nobody@example.com" }) }

    via_proxy(:post, "/password_reset.html/", params: { email: "nobody@example.com" })
    assert_response :too_many_requests
  end

  test "the same goes for hourly and API limits" do
    10.times { |i| via_proxy(:get, [ "/email_confirmation/new", "/email_confirmation/new/", "/email_confirmation/new.html" ][i % 3], params: { token: "x" }) }
    via_proxy(:head, "/email_confirmation/new/", params: { token: "x" })
    assert_response :too_many_requests
    assert_equal "3580", response.headers["Retry-After"]

    10.times { |i| via_proxy(:post, [ "/api/v1/auth/login", "/api/v1/auth/login/", "/api/v1/auth/login.json" ][i % 3], params: { email: "n@example.com", password: "x" }) }
    via_proxy(:post, "//api//v1/auth/login/", params: { email: "n@example.com", password: "x" })
    assert_throttled retry_after: 40, json: true
  end

  test "browser paths with a .json suffix get the JSON response" do
    10.times { via_proxy(:post, "/sessions", params: { email: "nobody@example.com", password: "x" }) }

    via_proxy(:post, "/sessions.json", params: { email: "nobody@example.com", password: "x" })
    assert_throttled retry_after: 40, json: true
  end

  test "Retry-After is what is left of the window" do
    travel_to Time.at(1_800_000_059)
    11.times { via_proxy(:post, "/sessions", params: { email: "nobody@example.com", password: "x" }) }

    assert_throttled retry_after: 1
  end

  # --- API and OAuth --------------------------------------------------------------------------

  test "API requests are refused after 100 an hour on one token, JSON" do
    100.times do |i|
      via_proxy(:get, "/api/v1/accounts", ip: "198.51.100.#{i % 50 + 1}", headers: { "Authorization" => "Bearer token-one" })
      assert_response :unauthorized
    end

    via_proxy(:get, "/api/v1/accounts", ip: "198.51.100.200", headers: { "Authorization" => "Bearer token-one" })
    assert_throttled retry_after: 3580, json: true

    via_proxy(:get, "/api/v1/accounts", ip: "198.51.100.200", headers: { "Authorization" => "Bearer token-two" })
    assert_response :unauthorized
  end

  test "API requests are refused after 200 an hour from one IP whatever the token" do
    200.times do |i|
      via_proxy(:get, "/api/v1/accounts", headers: { "Authorization" => "Bearer token-#{i}" })
      assert_response :unauthorized
    end

    via_proxy(:get, "/api/v1/accounts", headers: { "Authorization" => "Bearer token-new" })
    assert_throttled retry_after: 3580, json: true
  end

  test "the OAuth token endpoint is refused after 10 a minute from one IP, JSON, whatever the path spelling" do
    10.times { |i| via_proxy(:post, [ "/oauth/token", "/oauth/token/", "/oauth/token.json" ][i % 3], params: { grant_type: "password" }) }

    via_proxy(:post, "/oauth/token", params: { grant_type: "password" })
    assert_throttled retry_after: 40, json: true
  end

  private

    # Behind the proxy: it is the peer, and X-Forwarded-For ends with the visitor (after anything the visitor forged).
    def via_proxy(verb, path, ip: VISITOR, forged: nil, headers: {}, env: {}, **options)
      forwarded = [ forged, ip ].compact.join(", ")
      process verb, path, headers: headers.merge("X-Forwarded-For" => forwarded), env: env.merge("REMOTE_ADDR" => PROXY), **options
    end

    def assert_throttled(retry_after:, json: false)
      assert_response :too_many_requests
      assert_equal retry_after.to_s, response.headers["Retry-After"]

      if json
        assert_equal "application/json", response.media_type
        assert_equal "Rate limit exceeded. Try again later.", response.parsed_body["error"]
      else
        assert_equal "text/html", response.media_type
        assert_includes response.body, "Too many attempts"
      end
    end
end
