require "date"
require "time"

module BillingB2bDeliveryTime
  class Invalid < StandardError; end

  FORMAT = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?(Z|[+-]\d{2}:\d{2})\z/

  def self.parse!(value)
    match = FORMAT.match(value) if value.is_a?(String)
    raise Invalid, "An ISO8601 timestamp with an explicit offset is required" unless match

    year, month, day, hour, minute, second = match.captures.first(6).map(&:to_i)
    raise Invalid, "Invalid date or time" unless Date.valid_date?(year, month, day) &&
      hour < 24 && minute < 60 && second < 60

    zone = match[8]
    raise Invalid, "An unknown zero offset is not supported" if zone == "-00:00"
    unless zone == "Z"
      zone_hour, zone_minute = zone[1..].split(":").map(&:to_i)
      raise Invalid, "Invalid offset" unless zone_hour <= 14 && zone_minute < 60 &&
        (zone_hour < 14 || zone_minute.zero?)
    end
    time = Time.iso8601(value)
    offset = time.utc_offset
    [ time.utc, offset ]
  rescue ArgumentError
    raise Invalid, "Invalid date or time"
  end
end
