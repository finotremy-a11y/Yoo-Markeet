require "open3"
require "tmpdir"
require "fileutils"
require "digest"
require "json"
require "securerandom"
require "pathname"

# No arbitrary source, destination or backup can be supplied to this test-only harness.
class SyntheticExportRestoreExercise
  class Failure < StandardError; end

  attr_reader :root, :manifest

  def initialize(enabled: false)
    raise Failure, "Synthetic restore requires test environment and explicit consent" unless
      ENV["RAILS_ENV"] == "test" && enabled == true

    @token = SecureRandom.hex(12)
    @databases = {}
    @root = Dir.mktmpdir("yoo-synthetic-restore-")
    @root_identity = File.stat(@root).ino
    File.write(File.join(@root, "owner"), @token)
    @project = File.expand_path("../..", __dir__)
    @manifest = nil
    @lock = File.open(File.join(@root, "exercise.lock"), File::RDWR | File::CREAT, 0o600)
    raise Failure, "Synthetic exercise busy" unless @lock.flock(File::LOCK_EX | File::LOCK_NB)
  end

  def prepare
    raise Failure, "Exercise already prepared" if @databases.any?

    create_database("source")
    %w[source-storage restored-storage].each { Dir.mkdir(path(it)) }
    command(env("source"), "bin/rails", "db:schema:load")
    worker("source", "seed")
  end

  def backup
    verify_owned!("source")
    raise Failure, "Backup already exists" if File.exist?(path("database.dump"))

    before = worker("source", "snapshot")
    command(local_env, "pg_dump", "--format=custom", "--no-owner", "--no-privileges",
      "--file", path("database.dump"), @databases.fetch("source"))
    files = storage_manifest("source-storage")
    Dir.mkdir(path("backup-storage"))
    files.each_key do |relative|
      target = path("backup-storage/#{relative}")
      FileUtils.mkdir_p(File.dirname(target))
      FileUtils.copy_file(path("source-storage/#{relative}"), target)
    end
    raise Failure, "Source changed during backup" unless before == worker("source", "snapshot") &&
      files == storage_manifest("source-storage")

    @manifest = { schema: before.fetch("schema"), database_sha256: Digest::SHA256.file(path("database.dump")).hexdigest,
      files: files, integrity: before,
      tools: { pg_dump: command(local_env, "pg_dump", "--version").strip,
        pg_restore: command(local_env, "pg_restore", "--version").strip } }
    @manifest
  end

  def restore
    verify_backup!
    raise Failure, "Restore destination already created" if @databases.key?("restored")
    raise Failure, "Restore storage must be empty" unless Dir.empty?(path("restored-storage"))

    create_database("restored")
    command(local_env, "pg_restore", "--exit-on-error", "--no-owner", "--no-privileges",
      "--dbname", @databases.fetch("restored"), path("database.dump"))
    @manifest.fetch(:files).each_key do |relative|
      target = path("restored-storage/#{relative}")
      FileUtils.mkdir_p(File.dirname(target))
      FileUtils.copy_file(path("backup-storage/#{relative}"), target)
    end
    raise Failure, "Restored content does not match backup" unless
      storage_manifest("restored-storage") == @manifest[:files] && worker("restored", "snapshot") == @manifest[:integrity]

    @restoration_verified = true
    true
  end

  def invalidate
    verify_restoration!
    worker("restored", "invalidate")
  end

  def verify_invalidation
    verify_restoration!
    worker("restored", "verify_invalidation")
  end

  def delete_exports(fault: nil)
    verify_restoration!
    raise Failure, "Unsupported synthetic fault" unless [ nil, "storage", "shared" ].include?(fault)

    worker("restored", "delete", fault: fault)
  end

  def remove_shared_fixture
    verify_restoration!
    worker("restored", "remove_shared_fixture")
  end

  def verify
    verify_restoration!
    restored = worker("restored", "snapshot")
    changed = restored.fetch("business").keys.select { restored["business"][it] != @manifest[:integrity]["business"][it] }
    raise Failure, "Business data or retained journals changed: #{changed.join(', ')}" if changed.any?
    raise Failure, "Retained media metadata changed" unless
      restored.fetch("retained_media") == @manifest[:integrity].fetch("retained_media")
    raise Failure, "Restored exports remain" unless restored.fetch("exports").values.all?(&:empty?)
    raise Failure, "Source exercise was modified" unless worker("source", "snapshot") == @manifest[:integrity] &&
      storage_manifest("source-storage") == @manifest[:files]
    retained = storage_manifest("restored-storage")
    expected = @manifest[:files].reject { |relative, _| @manifest[:integrity]["export_files"].include?(relative) }
    raise Failure, "Unexpected storage mutations" unless retained == expected

    { status: "complete", domains: %w[orders professional_customers], integrity_verified: true,
      retained_files: retained.size, synthetic_only: true }
  end

  def snapshot_restored
    worker("restored", "snapshot")
  end

  def close
    verify_root!
    @databases.keys.reverse_each do |role|
      verify_owned!(role)
      command(local_env, "dropdb", @databases.fetch(role))
      @databases.delete(role)
    end
    @lock.close
    # This exact directory was created by this instance; never accept a caller-supplied path.
    FileUtils.remove_entry(@root)
  end

  private
    def verify_restoration!
      raise Failure, "Restoration has not passed integrity checks" unless @restoration_verified

      verify_owned!("restored")
    end

    def path(relative)
      verify_root!
      raise Failure, "Unsafe exercise path" if Pathname.new(relative).absolute? || relative.split("/").include?("..")

      target = File.join(@root, relative)
      current = @root
      relative.split("/").each do |component|
        current = File.join(current, component)
        raise Failure, "Symlink in exercise path" if File.symlink?(current)
      end
      target
    end

    def verify_root!
      raise Failure, "Exercise ownership lost" unless File.directory?(@root) && !File.symlink?(@root) &&
        File.stat(@root).ino == @root_identity && !File.symlink?(File.join(@root, "owner")) &&
        File.read(File.join(@root, "owner")) == @token
    end

    def local_env
      ENV.keys.grep(/\A(?:PG|DATABASE_URL|.*_DATABASE_URL|RAILS_ENV|ACTIVE_STORAGE_TEST_ROOT|EXPORT_DIAGNOSTIC_TEST_ROOT|SYNTHETIC_RESTORE_)/)
        .to_h { [ it, nil ] }.merge("RAILS_ENV" => "test", "PGHOST" => "/var/run/postgresql")
    end

    def env(role)
      local_env.merge("DATABASE_URL" => "postgresql:///#{@databases.fetch(role)}?host=/var/run/postgresql",
        "ACTIVE_STORAGE_TEST_ROOT" => path("#{role}-storage"),
        "EXPORT_DIAGNOSTIC_TEST_ROOT" => path("unused-diagnostic"),
        "SYNTHETIC_RESTORE_TOKEN" => @token, "SYNTHETIC_RESTORE_ROLE" => role,
        "SYNTHETIC_RESTORE_ROOT" => @root)
    end

    def create_database(role)
      name = "yoo_restore_#{@token}_#{role}_test"
      command(local_env, "createdb", "--template=template0", name)
      @databases[role] = name
      command(local_env, "psql", "--no-psqlrc", "--set=ON_ERROR_STOP=1", "--dbname", name,
        "--command", "COMMENT ON DATABASE #{name} IS '#{@token}'")
      verify_owned!(role)
    end

    def verify_owned!(role)
      verify_root!
      name = @databases.fetch(role)
      raise Failure, "Unexpected database" unless name == "yoo_restore_#{@token}_#{role}_test"

      owner = command(local_env, "psql", "--no-psqlrc", "--tuples-only", "--no-align",
        "--set=ON_ERROR_STOP=1", "--dbname", name, "--command",
        "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database()").strip
      raise Failure, "Database ownership not proven" unless owner == @token
    end

    def worker(role, action, fault: nil)
      verify_owned!(role)
      output = command(env(role).merge("SYNTHETIC_RESTORE_FAULT" => fault),
        "bin/rails", "runner", "test/test_helpers/synthetic_export_restore_worker.rb", action)
      JSON.parse(output.lines.find { it.start_with?("{\"synthetic_restore\":") }).fetch("synthetic_restore")
    rescue JSON::ParserError, TypeError, NoMethodError
      raise Failure, "Invalid synthetic worker result"
    end

    def command(environment, *arguments)
      output, _error, status = Open3.capture3(environment, *arguments, chdir: @project)
      raise Failure, "Synthetic #{File.basename(arguments.first)} operation failed (#{status.exitstatus})" unless status.success?

      output
    end

    def storage_manifest(directory)
      root = path(directory)
      raise Failure, "Storage root is unsafe" unless File.directory?(root) && !File.symlink?(root)

      result = {}
      walk = lambda do |parent|
        Dir.each_child(parent) do |name|
          entry = File.join(parent, name)
          stat = File.lstat(entry)
          raise Failure, "Symlink or special file in synthetic storage" unless stat.directory? || stat.file?

          if stat.directory?
            walk.call(entry)
          else
            relative = entry.delete_prefix("#{root}/")
            result[relative] = { "size" => stat.size, "sha256" => Digest::SHA256.file(entry).hexdigest }
          end
        end
      end
      walk.call(root)
      result.sort.to_h
    end

    def verify_backup!
      raise Failure, "No synthetic manifest" unless @manifest
      raise Failure, "Backup digest mismatch" unless Digest::SHA256.file(path("database.dump")).hexdigest ==
        @manifest.fetch(:database_sha256)
      raise Failure, "Backup files changed or missing" unless storage_manifest("backup-storage") == @manifest.fetch(:files)
    end
end
