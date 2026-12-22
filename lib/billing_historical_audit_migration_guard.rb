require "json"

module BillingHistoricalAuditMigrationGuard
  class Unavailable < RuntimeError; end

  MANIFEST_PATH = "/work/billing-historical-audit-migration.json"
  OWNER_PATH = "/work/owner"
  ERROR = "Historical audit migration requires its authorized disposable laboratory"
  private_constant :MANIFEST_PATH, :OWNER_PATH, :ERROR

  def self.verify!(connection:)
    raise Unavailable, ERROR unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1"
    raise Unavailable, ERROR unless Process.uid == 1000 && File.readlink("/proc/1/root") == "/"

    manifest = JSON.parse(read_owned_file!(MANIFEST_PATH, 4096))
    token = read_owned_file!(OWNER_PATH, 24)
    keys = %w[database_oid mount_namespace network_namespace pid_namespace postmaster_started_at system_identifier token]
    raise Unavailable, ERROR unless manifest.is_a?(Hash) && manifest.keys.sort == keys &&
      token.match?(/\A[0-9a-f]{24}\z/) && manifest["token"] == token &&
      manifest["system_identifier"].is_a?(String) && manifest["system_identifier"].match?(/\A[0-9]+\z/) &&
      manifest["database_oid"].is_a?(Integer) && manifest["database_oid"].positive? &&
      manifest["postmaster_started_at"].is_a?(String)

    { "mount_namespace" => "mnt", "network_namespace" => "net", "pid_namespace" => "pid" }.each do |key, name|
      namespace = File.readlink("/proc/self/ns/#{name}")
      raise Unavailable, ERROR unless manifest[key] == namespace && namespace == File.readlink("/proc/1/ns/#{name}")
    end
    raise Unavailable, ERROR if manifest["pid_namespace"] == "pid:[4026531836]"

    configs = ActiveRecord::Base.configurations.configs_for(env_name: "test")
    config = connection.pool.db_config.configuration_hash
    raise Unavailable, ERROR unless configs.one? && config == configs.sole.configuration_hash
    allowed_keys = %i[adapter database encoding host max_connections migrations_paths password port user username]
    raise Unavailable, ERROR unless (config.keys - allowed_keys).empty?
    raise Unavailable, ERROR unless config[:adapter] == "postgresql" &&
      config[:database] == "isolated_billing_test" && config[:host] == "/run/postgresql" &&
      config[:user] == "lab" && (config[:username].nil? || config[:username] == "lab") &&
      (config[:port].nil? || config[:port].to_s == "5432")
    raise Unavailable, ERROR unless ENV["PGHOST"] == "/run/postgresql" && ENV["PGPORT"] == "5432" &&
      ENV["PGUSER"] == "lab" && ENV["PGDATABASE"] == "isolated_billing_test"
    raise Unavailable, ERROR if %w[PGHOSTADDR PGSERVICE PGSERVICEFILE PGOPTIONS PGREQUIRESSL].any? { |key| ENV.key?(key) }

    row = connection.select_one(<<~SQL)
      SELECT current_database() AS database_name, current_user AS database_user,
        session_user AS session_user, pg_catalog.inet_server_addr() IS NULL AS local_socket,
        pg_catalog.current_schemas(false) = ARRAY['public']::name[] AS isolated_search_path,
        pg_catalog.current_setting('listen_addresses') AS listen_addresses,
        pg_catalog.current_setting('data_directory') AS data_directory,
        pg_catalog.current_setting('unix_socket_directories') AS socket_directory,
        (SELECT oid FROM pg_catalog.pg_database WHERE datname = current_database()) AS database_oid,
        (SELECT system_identifier::text FROM pg_catalog.pg_control_system()) AS system_identifier,
        pg_catalog.pg_postmaster_start_time()::text AS postmaster_started_at
    SQL
    raise Unavailable, ERROR unless row["database_name"] == "isolated_billing_test" &&
      row["database_user"] == "lab" && row["session_user"] == "lab" &&
      row["local_socket"] == true && row["isolated_search_path"] == true &&
      row["listen_addresses"] == "" && row["data_directory"] == "/work/data" &&
      row["socket_directory"] == "/run/postgresql" && row["database_oid"].to_i == manifest["database_oid"] &&
      row["system_identifier"] == manifest["system_identifier"] &&
      row["postmaster_started_at"] == manifest["postmaster_started_at"]
    true
  rescue JSON::ParserError, SystemCallError, TypeError
    raise Unavailable, ERROR
  end

  def self.read_owned_file!(path, maximum)
    File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
      stat = file.stat
      raise Unavailable, ERROR unless stat.file? && stat.uid == Process.uid &&
        stat.nlink == 1 && (stat.mode & 0o077).zero? && stat.size <= maximum

      content = file.read(maximum + 1)
      raise Unavailable, ERROR if content.bytesize > maximum

      content
    end
  end
  private_class_method :read_owned_file!
end
