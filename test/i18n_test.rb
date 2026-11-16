require "test_helper"

class I18nTest < ActiveSupport::TestCase
  STATIC_KEY = /(?<![\w.])(?:I18n\.)?t\(\s*"([a-z0-9_]+(?:\.[a-z0-9_]+)+)"/

  test "missing translations raise in the test environment" do
    assert Rails.application.config.i18n.raise_on_missing_translations
  end

  test "every statically referenced translation key exists in French" do
    missing = Dir[Rails.root.join("app/**/*.{rb,erb}")].flat_map do |path|
      File.read(path).scan(STATIC_KEY).flatten.reject { |key| I18n.exists?(key, :fr) }.map { |key| "#{path.delete_prefix("#{Rails.root}/")}: #{key}" }
    end

    assert_empty missing
  end
end
