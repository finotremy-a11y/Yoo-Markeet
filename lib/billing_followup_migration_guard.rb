require "json"

module BillingFollowupMigrationGuard
  class Unavailable < RuntimeError; end

  MANIFEST_PATH = "/work/billing-followup-migration.json"
  OWNER_PATH = "/work/owner"
  ERROR = "B2C follow-up migration requires its authorized disposable harness"
  private_constant :MANIFEST_PATH, :OWNER_PATH, :ERROR

  def self.verify!(pool: ActiveRecord::Base.connection_pool)
    raise Unavailable, ERROR unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1"
    raise Unavailable, ERROR unless Process.uid == 1000 && File.readlink("/proc/1/root") == "/"

    manifest = JSON.parse(read_owned_file!(MANIFEST_PATH, 4096))
    token = read_owned_file!(OWNER_PATH, 24)
    raise Unavailable, ERROR unless token.match?(/\A[0-9a-f]{24}\z/) &&
      manifest.is_a?(Hash) && manifest.keys.sort == %w[database_oid postmaster_started_at system_identifier token] &&
      manifest["token"] == token && manifest["system_identifier"].is_a?(String) &&
      manifest["system_identifier"].match?(/\A[0-9]+\z/) &&
      manifest["database_oid"].is_a?(Integer) && manifest["database_oid"].positive? &&
      manifest["postmaster_started_at"].is_a?(String)

    configs = ActiveRecord::Base.configurations.configs_for(env_name: "test")
    raise Unavailable, ERROR unless configs.one?
    config = pool.db_config.configuration_hash
    raise Unavailable, ERROR unless config == configs.sole.configuration_hash
    allowed_keys = %i[adapter database encoding host max_connections migrations_paths password port user username]
    raise Unavailable, ERROR unless (config.keys - allowed_keys).empty?
    raise Unavailable, ERROR unless config[:adapter] == "postgresql" &&
      config[:database] == "isolated_billing_test" && config[:host] == "/run/postgresql" &&
      config[:user] == "lab" && (config[:username].nil? || config[:username] == "lab") &&
      (config[:port].nil? || config[:port].to_s == "5432")
    raise Unavailable, ERROR unless ENV["PGHOST"] == "/run/postgresql" && ENV["PGPORT"] == "5432" &&
      ENV["PGUSER"] == "lab" && ENV["PGDATABASE"] == "isolated_billing_test"
    raise Unavailable, ERROR if %w[PGHOSTADDR PGSERVICE PGSERVICEFILE PGOPTIONS PGREQUIRESSL].any? { |key| ENV.key?(key) }

    row = pool.with_connection do |connection|
      connection.select_one(<<~SQL)
        SELECT current_database() AS database_name, current_user AS database_user,
          pg_catalog.inet_server_addr() IS NULL AS local_socket,
          pg_catalog.current_setting('listen_addresses') AS listen_addresses,
          pg_catalog.current_setting('data_directory') AS data_directory,
          pg_catalog.current_setting('unix_socket_directories') AS socket_directory,
          (SELECT oid FROM pg_catalog.pg_database WHERE datname = current_database()) AS database_oid,
          (SELECT system_identifier::text FROM pg_catalog.pg_control_system()) AS system_identifier,
          pg_catalog.pg_postmaster_start_time()::text AS postmaster_started_at
      SQL
    end
    raise Unavailable, ERROR unless row["database_name"] == "isolated_billing_test" &&
      row["database_user"] == "lab" && row["local_socket"] == true &&
      row["listen_addresses"] == "" && row["data_directory"] == "/work/data" &&
      row["socket_directory"] == "/run/postgresql" && row["database_oid"].to_i == manifest["database_oid"] &&
      row["system_identifier"] == manifest["system_identifier"] &&
      row["postmaster_started_at"] == manifest["postmaster_started_at"]

    true
  rescue JSON::ParserError, Errno::ENOENT, Errno::EACCES, Errno::EINVAL, TypeError
    raise Unavailable, ERROR
  end

  def self.read_owned_file!(path, maximum)
    stat = File.lstat(path)
    raise Unavailable, ERROR unless stat.file? && stat.uid == Process.uid &&
      (stat.mode & 0o077).zero? && stat.size <= maximum

    File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(maximum + 1) }
  end
  private_class_method :read_owned_file!
end
