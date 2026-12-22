require "rack"

class LocalDemoRequestGate
  READ_PATHS = %w[
    / /session/new /catalog/products /catalog/categories /catalog/shops
    /orders /seller /seller/orders /icon.png /icon.svg
  ].freeze
  DETAIL_PATH = %r{\A/(?:catalog/products|catalog/shops|orders|seller/orders)/[1-9]\d*\z}
  ASSET_PATH = %r{\A/assets/[a-zA-Z0-9_-]+(?:/[a-zA-Z0-9_-]+)*[a-zA-Z0-9_.-]*\z}
  private_constant :READ_PATHS, :DETAIL_PATH, :ASSET_PATH

  def initialize(app)
    @app = app
  end

  def call(env)
    return forbidden if env.key?("HTTP_X_HTTP_METHOD_OVERRIDE") || env.key?("rack.methodoverride.original_method")

    request = Rack::Request.new(env)
    return @app.call(env) if permitted?(request)

    forbidden
  end

  private
    def permitted?(request)
      if request.get?
        path = request.path_info
        READ_PATHS.include?(path) || DETAIL_PATH.match?(path) ||
          (ASSET_PATH.match?(path) && !path.include?(".."))
      elsif request.post? && request.path_info == "/session" && request.form_data?
        !request.POST.key?("_method")
      else
        false
      end
    end

    def forbidden
      [ 403, { "content-type" => "text/plain; charset=utf-8", "cache-control" => "no-store" },
        [ "Action non autorisée pendant la démonstration." ] ]
    end
end
