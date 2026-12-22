require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"

class DockerEntrypointTest < Minitest::Test
  ENTRYPOINT = File.expand_path("../../bin/docker-entrypoint", __dir__)

  def setup
    @directory = Dir.mktmpdir("docker-entrypoint-test")
    FileUtils.mkdir_p(File.join(@directory, "bin"))
    rails = File.join(@directory, "bin", "rails")
    File.write(rails, "#!/bin/sh\nprintf '%s\\n' \"$*\"\n")
    FileUtils.chmod(0o755, rails)
  end

  def teardown
    FileUtils.remove_entry_secure(@directory)
  end

  def test_development_and_test_prepare_before_starting_the_server
    [ "development", "test" ].each do |environment|
      stdout, stderr, status = run_entrypoint({ "RAILS_ENV" => environment, "RACK_ENV" => nil }, "./bin/rails", "server")
      assert status.success?
      assert_equal "db:prepare\nserver\n", stdout
      assert_empty stderr
    end
  end

  def test_other_environments_warn_and_start_without_preparation
    [ "production", "staging" ].each do |environment|
      stdout, stderr, status = run_entrypoint({ "RAILS_ENV" => environment, "RACK_ENV" => nil }, "./bin/rails", "server")
      assert status.success?
      assert_equal "server\n", stdout
      assert_includes stderr, "preparation manuelle autorisee"
    end
  end

  def test_environment_fallback_and_precedence_match_rails
    stdout, _stderr, status = run_entrypoint({ "RAILS_ENV" => nil, "RACK_ENV" => nil }, "./bin/rails", "server")
    assert status.success?
    assert_equal "db:prepare\nserver\n", stdout

    stdout, stderr, status = run_entrypoint({ "RAILS_ENV" => "", "RACK_ENV" => "production" }, "./bin/rails", "server")
    assert status.success?
    assert_equal "server\n", stdout
    assert_includes stderr, "preparation manuelle autorisee"

    stdout, _stderr, status = run_entrypoint({ "RAILS_ENV" => "production", "RACK_ENV" => "test" }, "./bin/rails", "server")
    assert status.success?
    assert_equal "server\n", stdout
  end

  def test_non_server_commands_are_passed_through_without_preparation
    stdout, stderr, status = run_entrypoint({ "RAILS_ENV" => "production" }, "./bin/rails", "runner")
    assert status.success?
    assert_equal "runner\n", stdout
    assert_empty stderr
  end

  private
    def run_entrypoint(environment, *command)
      Open3.capture3(environment, "bash", ENTRYPOINT, *command, chdir: @directory)
    end
end
