require "minitest/autorun"
require "rack/mock"
require "rack/method_override"
require_relative "../../lib/local_demo_request_gate"

class LocalDemoRequestGateTest < Minitest::Test
  def setup
    @calls = []
    application = ->(env) {
      @calls << [ env.fetch("REQUEST_METHOD"), env.fetch("PATH_INFO") ]
      [ 200, { "content-type" => "text/plain" }, [ "passed" ] ]
    }
    @request = Rack::MockRequest.new(LocalDemoRequestGate.new(Rack::MethodOverride.new(application)))
  end

  def test_allows_only_the_selected_pages_and_assets
    %w[/ /session/new /catalog/products /catalog/categories /catalog/shops /catalog/products/1
      /catalog/shops/2 /orders /orders/3 /seller /seller/orders /seller/orders/4
      /assets/application-123.css /assets/controllers/menu.js /icon.svg].each do |path|
      assert_equal 200, @request.get(path).status, path
    end
    assert_equal 200, @request.get("/catalog/products?q=synthetic").status
  end

  def test_allows_a_normal_login_without_allowing_method_overrides
    assert_equal 200, @request.post("/session", params: { "email_address" => "synthetic@example.invalid" }).status
    before = @calls.dup
    assert_equal 403, @request.post("/session", params: { "_method" => "delete" }).status
    assert_equal 403, @request.post("/session", "HTTP_X_HTTP_METHOD_OVERRIDE" => "DELETE").status
    assert_equal 403, @request.post("/session", "CONTENT_TYPE" => "application/json", input: "{}").status
    assert_equal before, @calls
  end

  def test_rejects_all_other_methods_and_sensitive_paths_without_calling_the_application
    [
      [ :post, "/orders" ], [ :post, "/catalog/products/1/cart_item" ],
      [ :patch, "/seller/orders/1" ], [ :delete, "/session" ],
      [ :get, "/passwords/new" ], [ :post, "/registration" ],
      [ :get, "/invoice_drafts/1" ], [ :get, "/orders/1/b2c_invoice" ],
      [ :post, "/seller/billing_requests" ], [ :get, "/cable" ],
      [ :get, "/assets/../secret" ], [ :get, "/orders/1.json" ],
      [ :get, "/catalog/products/0" ], [ :get, "/unknown" ]
    ].each do |method, path|
      assert_equal 403, @request.public_send(method, path).status, "#{method} #{path}"
    end
    assert_empty @calls
  end

  def test_rejects_a_request_already_changed_by_method_override
    application = ->(_) { flunk "application was called" }
    request = Rack::MockRequest.new(Rack::MethodOverride.new(LocalDemoRequestGate.new(application)))
    assert_equal 403, request.post("/session", params: { "_method" => "GET" }).status
    assert_equal 403, request.post("/session", "HTTP_X_HTTP_METHOD_OVERRIDE" => "DELETE").status
  end
end
