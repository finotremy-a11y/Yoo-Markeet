class FulfillmentSnapshot
  def self.call(slot:, point:)
    {
      "point" => { "id" => point.id, "mode" => point.mode, "name" => point.name,
        "location" => point.location, "instructions" => point.instructions },
      "slot_id" => slot.id,
      "slot" => { "starts_at" => slot.starts_at.iso8601(6), "ends_at" => slot.ends_at.iso8601(6),
        "closes_at" => slot.closes_at.iso8601(6), "capacity" => slot.capacity }
    }
  end
end
