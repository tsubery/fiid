require "test_helper"
require "webauthn/fake_client"

class PasskeysControllerTest < ActionDispatch::IntegrationTest
  setup do
    host! "admin.#{ENV.fetch('HOSTNAME')}"
    @origin = WebAuthn.configuration.allowed_origins.first
    @client = WebAuthn::FakeClient.new(@origin)
    @rp_id = WebAuthn.configuration.rp_id
  end

  # The test environment turns CSRF checks off; these tests need them on.
  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  def csrf_token_from_passkeys_page
    get "/admin/passkeys"
    assert_response :success
    css_select("meta[name=csrf-token]").first["content"]
  end

  def register(label, headers: {})
    post "/passkeys/create_options", headers: headers, as: :json
    assert_response :success
    options = response.parsed_body
    credential = @client.create(challenge: options["challenge"], rp_id: @rp_id)
    post "/passkeys/create", params: { label: label, credential: credential }, headers: headers, as: :json
    options
  end

  test "registering works with the csrf token the page renders" do
    authenticate
    with_forgery_protection do
      register("Laptop", headers: { "X-CSRF-Token" => csrf_token_from_passkeys_page })
    end
    assert_response :success
    assert_equal ["Laptop"], Passkey.pluck(:label)
  end

  test "registering is refused without a csrf token" do
    authenticate
    with_forgery_protection do
      %w[/passkeys/create_options /passkeys/create].each do |path|
        post path, as: :json
        assert_response :unprocessable_content, path
      end
    end
    assert_equal 0, Passkey.count
  end

  test "the page sends the csrf token with both registration requests" do
    authenticate
    get "/admin/passkeys"
    assert_includes response.body, "'X-CSRF-Token': meta.content"
    assert_equal 2, response.body.scan("headers: jsonHeaders()").size
  end

  # The registration script decodes c.id as a string
  test "existing passkeys are excluded by plain string id" do
    authenticate
    assert_empty register("First")["excludeCredentials"].to_a
    first = Passkey.sole

    options = register("Second")
    assert_response :success
    assert_equal [first.external_id], options["excludeCredentials"].map { |c| c["id"] }
    assert_equal 2, Passkey.count
  end

  test "registering requires an admin session" do
    post "/passkeys/create_options", as: :json
    assert_redirected_to login_url
    post "/passkeys/create", as: :json
    assert_redirected_to login_url
    assert_equal 0, Passkey.count
  end

  test "a registered passkey signs in" do
    authenticate
    register("Laptop")
    reset!
    host! "admin.#{ENV.fetch('HOSTNAME')}"

    post "/passkeys/authenticate_options", as: :json
    assertion = @client.get(challenge: response.parsed_body["challenge"], rp_id: @rp_id)
    post "/passkeys/authenticate", params: { credential: assertion }, as: :json
    assert_response :success

    get "/admin/passkeys"
    assert_response :success
  end
end
