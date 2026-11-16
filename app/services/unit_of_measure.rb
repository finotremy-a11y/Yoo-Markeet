class UnitOfMeasure
  UNITS = {
    "piece" => { fractional: false },
    "bunch" => { fractional: false },
    "basket" => { fractional: false },
    "bottle" => { fractional: false },
    "jar" => { fractional: false },
    "bag" => { fractional: false },
    "box" => { fractional: false },
    "dozen" => { fractional: false },
    "kg" => { fractional: true },
    "g" => { fractional: true },
    "L" => { fractional: true },
    "mL" => { fractional: true }
  }.freeze

  ALIASES = {
    "kilo" => "kg", "kilos" => "kg", "kilogramme" => "kg", "kilogrammes" => "kg", "kg" => "kg",
    "gramme" => "g", "grammes" => "g", "g" => "g",
    "litre" => "L", "litres" => "L", "l" => "L",
    "millilitre" => "mL", "millilitres" => "mL", "ml" => "mL",
    "pièce" => "piece", "pièces" => "piece", "pc" => "piece", "pcs" => "piece",
    "douzaine" => "dozen", "douzaines" => "dozen",
    "botte" => "bunch", "bottes" => "bunch",
    "barquette" => "basket", "barquettes" => "basket",
    "bouteille" => "bottle", "bouteilles" => "bottle",
    "pot" => "jar", "pots" => "jar",
    "sachet" => "bag", "sachets" => "bag",
    "caisse" => "box", "caisses" => "box"
  }.freeze

  def self.codes
    UNITS.keys
  end

  def self.fractional?(code)
    UNITS.fetch(code.to_s) { return false }.fetch(:fractional)
  end

  def self.label(code)
    I18n.t("units.#{code}", default: code.to_s)
  end

  def self.normalize_legacy(value)
    return if value.blank? || value.strip.casecmp("unité").zero? || value.strip.casecmp("unite").zero?

    ALIASES[value.strip.downcase]
  end
end
