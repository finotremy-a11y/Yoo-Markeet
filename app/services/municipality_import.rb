class MunicipalityImport
  def self.call(path:)
    data = JSON.parse(File.read(path))
    raise ArgumentError, "Expected a non-empty array of municipalities" unless data.is_a?(Array) && data.any?

    skipped = 0
    rows = data.filter_map do |entry|
      raise ArgumentError, "Invalid municipality entry" unless entry.is_a?(Hash) && entry["code"].is_a?(String) && entry["nom"].is_a?(String)
      center = entry["centre"]
      coordinates = center["coordinates"] if center.is_a?(Hash)
      unless coordinates.is_a?(Array) && coordinates.size == 2 && coordinates.all? { |coordinate| coordinate.is_a?(Numeric) }
        skipped += 1
        next
      end
      postal_codes = entry["codesPostaux"]
      raise ArgumentError, "Invalid postal codes" unless postal_codes.is_a?(Array) && postal_codes.all? { |code| code.is_a?(String) }
      municipality = Municipality.new(code: entry["code"], name: entry["nom"], postal_codes: postal_codes,
        latitude: coordinates[1], longitude: coordinates[0])
      raise ActiveRecord::RecordInvalid, municipality unless municipality.valid?(:import)

      municipality.attributes.slice("code", "name", "postal_codes", "latitude", "longitude")
    end
    raise ArgumentError, "No geocoded municipalities in the input" if rows.empty?
    raise ArgumentError, "Duplicate municipality code" unless rows.map { |row| row["code"] }.uniq.size == rows.size

    Municipality.transaction do
      rows.each_slice(500) { |batch| Municipality.upsert_all(batch, unique_by: :index_municipalities_on_code) }
      Shop.find_each { |shop| shop.update_municipality! }
    end
    { imported: rows.size, skipped_without_coordinates: skipped }
  end
end
