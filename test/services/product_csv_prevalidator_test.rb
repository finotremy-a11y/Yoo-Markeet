require "test_helper"
require "stringio"

class ProductCsvPrevalidatorTest < ActiveSupport::TestCase
  HEADER = %w[code name description category base_price unit minimum_quantity quantity_step].freeze

  setup do
    ProductCategory.create!(name: "Fruits")
    ProductCategory.create!(name: "Ancienne", archived_at: Time.current)
  end

  test "valid CSV accepts reordered headers, exact quantities and active categories without writes" do
    csv = "\uFEFFcategory;unit;name;code;base_price;description;quantity_step;minimum_quantity\n" \
      " Fruits ;kilogrammes;Pommes; P-1 ;2,50;;0,250;0,500\n" \
      "Fruits;piece;Poire;P-2;0;\"Deux\nlignes\";1;2\n"
    writes = []
    subscriber = ->(_name, _start, _finish, _id, payload) {
      writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i)
    }

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      result = ProductCsvPrevalidator.call(file: StringIO.new(csv))
      assert result.valid?
      assert_empty result.errors
    end
    assert_empty writes
  end

  test "errors identify each record and field without returning submitted content" do
    csv = build_csv(
      [ " SAME ", "", "", "", "-1", "unknown", "bad", "0" ],
      [ "SAME", "X" * 201, "X" * 10_001, "Ancienne", "1.999", "piece", "1.5", "0" ],
      [ "third", "Nom", "", "fruits", "21474836.48", "kg", "0.0001", "-1" ]
    )
    result = validate(csv)
    assert_not result.valid?
    assert_equal [
      [ 2, "name", :blank ], [ 2, "category", :blank ], [ 2, "base_price", :invalid ],
      [ 2, "unit", :unknown ], [ 2, "minimum_quantity", :invalid ], [ 2, "quantity_step", :invalid ],
      [ 3, "name", :too_long ], [ 3, "description", :too_long ], [ 3, "category", :unknown_or_archived ],
      [ 3, "base_price", :invalid ], [ 3, "minimum_quantity", :invalid ], [ 3, "quantity_step", :invalid ],
      [ 4, "category", :unknown_or_archived ], [ 4, "base_price", :invalid ],
      [ 4, "minimum_quantity", :invalid ], [ 4, "quantity_step", :invalid ],
      [ 2, "code", :duplicate ], [ 3, "code", :duplicate ]
    ], result.errors.map { |error| [ error.row, error.field, error.code ] }
  end

  test "mandatory fields and case-sensitive duplicate codes are checked after trimming" do
    csv = build_csv(
      [ "", "", "", "", "", "", "", "" ],
      [ "X", "Nom", "", "Fruits", "1", "kg", "1", "1" ],
      [ "x", "Nom", "", "Fruits", "1", "kg", "1", "1" ]
    )
    errors = validate(csv).errors
    assert_equal ProductCsvPrevalidator::REQUIRED_FIELDS.map { |field| [ 2, field, :blank ] },
      errors.map { |error| [ error.row, error.field, error.code ] }
  end

  test "codes use the same format as products after trimming" do
    rows = [ " 001/LOT ", "FRUIT-001", "A" * 100, "-LOT", "Pomme bio", "ÉTÉ", "A" * 101 ].map do |code|
      [ code, "Nom", "", "Fruits", "1", "kg", "1", "1" ]
    end
    assert_equal [ 5, 6, 7, 8 ].map { |number| [ number, "code", :invalid ] },
      validate(build_csv(*rows)).errors.map { |error| [ error.row, error.field, error.code ] }
  end

  test "internal analysis returns normalized records without changing the public errors-only result" do
    csv = build_csv([ " P01 ", " Nom ", "", " Fruits ", " 2,50 ", "kg", "1", "1" ])
    analysis = ProductCsvPrevalidator.analyze(file: StringIO.new(csv))
    assert analysis.valid?
    assert_equal 2, analysis.rows.sole.first
    assert_equal "P01", analysis.rows.sole.last.fetch("code")
    assert_equal "Nom", analysis.rows.sole.last.fetch("name")
    assert_not_respond_to validate(csv), :rows
  end

  test "file and header errors are explicit and fail the whole validation" do
    assert_file_error :invalid_file, ProductCsvPrevalidator.call(file: Object.new)
    assert_file_error :missing_headers, validate("")
    assert_file_error :invalid_encoding, validate("a;\xFF".b)
    assert_file_error :invalid_content, validate("#{HEADER.join(';')}\nA\0")
    assert_file_error :malformed_csv, validate("#{HEADER.join(';')}\n\"unterminated")
    assert_file_error :file_too_large, validate("a" * (ProductCsvPrevalidator::MAX_FILE_SIZE + 1))
    assert_file_error :duplicate_columns, validate("code;code;name\n")
    assert_file_error :missing_columns, validate("#{(HEADER - [ 'description' ]).join(';')}\n")
    assert_file_error :unknown_columns, validate("#{(HEADER + [ 'stock' ]).join(';')}\n")
    assert_file_error :unknown_columns, validate("#{HEADER.join(',')}\n")
    assert_file_error :invalid_row_count, validate("#{HEADER.join(';')}\n")
  end

  test "invalid column counts retain record numbers and count toward the row limit" do
    result = validate("#{HEADER.join(';')}\n\nincomplete;row\n")
    assert_equal [ [ 3, nil, :invalid_column_count ] ], result.errors.map { |e| [ e.row, e.field, e.code ] }
    assert_file_error :invalid_row_count, validate("#{HEADER.join(';')}\n" + ("bad;row\n" * 501))
  end

  test "record numbers remain stable with multiline fields and the row limit is exact" do
    result = validate(build_csv(
      [ "a", "Nom", "ligne 1\nligne 2", "Fruits", "1", "kg", "1", "1" ],
      [ "b", "Nom", "", "Inconnue", "1", "kg", "1", "1" ]
    ))
    assert_equal [ [ 3, "category", :unknown_or_archived ] ], result.errors.map { |e| [ e.row, e.field, e.code ] }

    rows = 500.times.map { |i| [ i.to_s, "Nom", "", "Fruits", "1", "kg", "1", "1" ] }
    assert validate(build_csv(*rows)).valid?
    assert_file_error :invalid_row_count, validate(build_csv(*(rows + [ rows.first ])))
  end

  test "price and quantity boundaries use existing exact parsers" do
    good = build_csv(
      [ "a", "Nom", "", "Fruits", "21474836,47", "kg", "999999999,999", "0,001" ],
      [ "b", "Nom", "", "Fruits", "0", "piece", "1.000", "2" ]
    )
    assert validate(good).valid?

    bad = build_csv(
      [ "a", "Nom", "", "Fruits", "1,000", "kg", "1000000000", "0.0001" ],
      [ "b", "Nom", "", "Fruits", "1 000", "piece", "1,5", "0" ]
    )
    assert_equal [
      [ 2, "base_price", :invalid ], [ 2, "minimum_quantity", :invalid ], [ 2, "quantity_step", :invalid ],
      [ 3, "base_price", :invalid ], [ 3, "minimum_quantity", :invalid ], [ 3, "quantity_step", :invalid ]
    ], validate(bad).errors.map { |error| [ error.row, error.field, error.code ] }
  end

  private
    def build_csv(*rows)
      CSV.generate(col_sep: ";") do |csv|
        csv << HEADER
        rows.each { |row| csv << row }
      end
    end

    def validate(csv)
      ProductCsvPrevalidator.call(file: StringIO.new(csv))
    end

    def assert_file_error(code, result)
      assert_not result.valid?
      assert_equal [ [ nil, nil, code ] ], result.errors.map { |error| [ error.row, error.field, error.code ] }
    end
end
