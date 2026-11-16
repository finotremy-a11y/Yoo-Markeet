class FulfillmentLocalTime
  def self.parse(value)
    unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d{1,6})?)?\z/)
      raise ArgumentError, "Invalid local fulfillment time"
    end

    local = DateTime.iso8601(value)
    zone = Time.find_zone!("Paris")
    raise ArgumentError, "Ambiguous or nonexistent local fulfillment time" unless zone.tzinfo.periods_for_local(local).one?

    zone.local(local.year, local.month, local.day, local.hour, local.min, local.sec + local.sec_fraction).utc
  end
end
