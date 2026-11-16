class FrenchBusinessDays
  # Metropolitan national holidays; local and overseas holidays are not included.
  def self.business_day?(date)
    date.wday != 0 && !holidays(date.year).include?(date)
  end

  def self.add(date, count)
    raise ArgumentError, "count must be non-negative" unless count.is_a?(Integer) && count >= 0

    while count.positive?
      date += 1
      count -= 1 if business_day?(date)
    end
    date
  end

  def self.holidays(year)
    easter = easter_sunday(year)
    [ Date.new(year, 1, 1), Date.new(year, 5, 1), Date.new(year, 5, 8),
      Date.new(year, 7, 14), Date.new(year, 8, 15), Date.new(year, 11, 1),
      Date.new(year, 11, 11), Date.new(year, 12, 25), easter + 1, easter + 39, easter + 50 ]
  end

  def self.easter_sunday(year)
    a = year % 19
    b, c = year.divmod(100)
    d, e = b.divmod(4)
    f = (b + 8) / 25
    g = (b - f + 1) / 3
    h = (19 * a + b - d - g + 15) % 30
    i, k = c.divmod(4)
    l = (32 + 2 * e + 2 * i - h - k) % 7
    m = (a + 11 * h + 22 * l) / 451
    month, day = (h + l - 7 * m + 114).divmod(31)
    Date.new(year, month, day + 1)
  end
  private_class_method :holidays, :easter_sunday
end
