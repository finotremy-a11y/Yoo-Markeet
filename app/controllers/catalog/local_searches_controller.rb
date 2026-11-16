module Catalog
  class LocalSearchesController < ApplicationController
    allow_unauthenticated_access
    around_action :without_tenant
    before_action :disable_caching
    rate_limit to: 60, within: 1.minute, only: :create, with: -> { head :too_many_requests }

    def new
      skip_authorization
    end

    def create
      skip_authorization
      @mode = params[:mode]
      @radius = Integer(params[:radius], exception: false) if params[:radius].is_a?(String)
      return invalid_search unless @radius&.between?(1, 500)

      coordinates = case @mode
      when "manual"
        manual_coordinates
      when "gps"
        gps_coordinates
      end
      return invalid_search unless coordinates

      latitude, longitude = coordinates
      shops = policy_scope(Shop, policy_scope_class: PublicShopPolicy::Scope).joins(:municipality)
      distance = <<~SQL.squish
        12742.0176 * asin(sqrt(LEAST(1.0,
          power(sin(radians(municipalities.latitude - ?) / 2), 2) +
          cos(radians(?)) * cos(radians(municipalities.latitude)) *
          power(sin(radians(municipalities.longitude - ?) / 2), 2))))
      SQL
      ActiveRecord::Base.logger.silence do
        @pagy, results = pagy(:offset, shops.where("#{distance} <= ?", latitude, latitude, longitude, @radius).order("shops.name", "shops.id"))
        @shops = results.to_a
      end
      render :new
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end

      def disable_caching
        response.headers["Cache-Control"] = "no-store"
      end

      def invalid_search
        flash.now[:alert] = t("local_search.invalid")
        render :new, status: :unprocessable_entity
      end

      def manual_coordinates
        @city = params[:city]
        @postal_code = params[:postal_code]
        return unless @city.is_a?(String) && @city.present? && @city.length <= 200
        return if @postal_code.present? && (!@postal_code.is_a?(String) || @postal_code.length > 20)

        candidates = Municipality.matching(city: @city, postal_code: @postal_code).limit(2).to_a
        return unless candidates.one?

        [ candidates.first.latitude.to_f, candidates.first.longitude.to_f ]
      end

      def gps_coordinates
        latitude = parse_coordinate(params[:latitude])
        longitude = parse_coordinate(params[:longitude])
        return unless latitude&.finite? && longitude&.finite? && latitude.between?(-90, 90) && longitude.between?(-180, 180)

        [ latitude, longitude ]
      end

      def parse_coordinate(value)
        Float(value, exception: false) if value.is_a?(String) && value.length <= 32
      end
  end
end
