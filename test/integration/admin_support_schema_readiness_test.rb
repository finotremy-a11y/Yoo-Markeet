require "test_helper"

class AdminSupportSchemaReadinessTest < ActionDispatch::IntegrationTest
  PATH = "/internal/admin-support-schema-readiness".freeze

  setup do
    @connection = ActiveRecord::Base.connection
    @connection.execute(<<~SQL)
      CREATE TEMP TABLE schema_migrations (version varchar PRIMARY KEY);
      INSERT INTO schema_migrations VALUES ('20261215130000');
      CREATE TEMP TABLE sessions (id bigserial PRIMARY KEY, admin_moderation_generation bigint NOT NULL DEFAULT 0);
      CREATE TEMP TABLE conversations (id bigserial PRIMARY KEY);
      CREATE TEMP TABLE admin_support_realtime_grants (
        id bigserial PRIMARY KEY,
        session_id bigint NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
        conversation_id bigint NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        generation bigint NOT NULL,
        expires_at timestamp NOT NULL,
        created_at timestamp NOT NULL,
        updated_at timestamp NOT NULL
      );
      CREATE UNIQUE INDEX temp_grant_identity ON admin_support_realtime_grants (session_id, conversation_id);
      CREATE INDEX temp_grant_conversation ON admin_support_realtime_grants (conversation_id);
      CREATE INDEX temp_grant_expiry ON admin_support_realtime_grants (expires_at);
    SQL
  end

  test "compatible schema is ready without changing data" do
    before = @connection.select_values("SELECT version FROM schema_migrations")
    2.times do
      get PATH
      assert_response :success
      assert_empty response.body
      assert_includes response.headers.fetch("Cache-Control"), "no-store"
    end
    assert_equal before, @connection.select_values("SELECT version FROM schema_migrations")
    assert_equal 0, @connection.select_value("SELECT count(*) FROM admin_support_realtime_grants")
  end

  test "missing migration or old and empty schemas fail closed" do
    @connection.execute("DELETE FROM schema_migrations")
    assert_unavailable
    @connection.execute("INSERT INTO schema_migrations VALUES ('20261215130000')")
    @connection.execute("ALTER TABLE sessions DROP COLUMN admin_moderation_generation")
    assert_unavailable
    @connection.execute("DROP TABLE admin_support_realtime_grants")
    assert_unavailable
  end

  test "missing required columns, valid indexes or cascading foreign keys fail closed" do
    @connection.execute("ALTER TABLE admin_support_realtime_grants DROP COLUMN generation")
    assert_unavailable
    @connection.execute("ALTER TABLE admin_support_realtime_grants ADD COLUMN generation bigint NOT NULL DEFAULT 0")
    @connection.execute("DROP INDEX temp_grant_identity")
    assert_unavailable
    @connection.execute("CREATE UNIQUE INDEX temp_grant_identity ON admin_support_realtime_grants (session_id, conversation_id)")
    @connection.execute("ALTER TABLE admin_support_realtime_grants DROP CONSTRAINT admin_support_realtime_grants_session_id_fkey")
    assert_unavailable
  end

  test "a partial unique index and an invalid generation definition are not accepted" do
    @connection.execute("ALTER TABLE sessions ALTER COLUMN admin_moderation_generation DROP NOT NULL")
    assert_unavailable
    @connection.execute("ALTER TABLE sessions ALTER COLUMN admin_moderation_generation SET NOT NULL")
    @connection.execute("DROP INDEX temp_grant_identity")
    @connection.execute(<<~SQL)
      CREATE UNIQUE INDEX temp_grant_identity ON admin_support_realtime_grants (session_id, conversation_id)
      WHERE generation > 0
    SQL
    assert_unavailable
  end

  test "readiness never uses a cached earlier result" do
    ActiveRecord::Base.cache do
      get PATH
      assert_response :success
      @connection.raw_connection.exec("DELETE FROM schema_migrations")
      assert_unavailable
    end
  end

  test "database failures expose no details and do not cache the response" do
    pool = ActiveRecord::Base.connection_pool
    original = pool.method(:with_connection)
    previous_logger = Rails.logger
    log = StringIO.new
    Rails.logger = ActiveSupport::Logger.new(log)
    pool.define_singleton_method(:with_connection) { |*| raise ActiveRecord::ConnectionNotEstablished, "sensitive synthetic detail" }
    assert_unavailable
    assert_includes log.string, "admin_support_schema_readiness.unavailable"
    assert_not_includes log.string, "sensitive synthetic detail"
  ensure
    pool.define_singleton_method(:with_connection, original) if pool && original
    Rails.logger = previous_logger if previous_logger
  end

  test "least privilege role works without schema modification rights" do
    skip "Set READINESS_RESTRICTED_ROLE=1 only on an isolated PostgreSQL instance" unless ENV["READINESS_RESTRICTED_ROLE"] == "1"

    schema = @connection.select_value("SELECT pg_my_temp_schema()::regnamespace::text")
    @connection.execute(<<~SQL)
      GRANT USAGE ON SCHEMA #{@connection.quote_table_name(schema)} TO readiness_restricted;
      GRANT SELECT (version) ON schema_migrations TO readiness_restricted;
      GRANT SELECT (admin_moderation_generation), UPDATE (admin_moderation_generation) ON sessions TO readiness_restricted;
      GRANT SELECT (id, session_id, conversation_id, generation, expires_at, created_at, updated_at),
            INSERT (session_id, conversation_id, generation, expires_at, created_at, updated_at),
            UPDATE (generation, expires_at, updated_at)
        ON admin_support_realtime_grants TO readiness_restricted;
      GRANT USAGE ON SEQUENCE admin_support_realtime_grants_id_seq TO readiness_restricted;
      SET LOCAL ROLE readiness_restricted;
    SQL
    get PATH
    assert_response :success
    assert_not @connection.select_value("SELECT has_schema_privilege(current_user, current_schema(), 'CREATE')")
    assert_not @connection.select_value("SELECT has_table_privilege(current_user, 'admin_support_realtime_grants', 'DELETE')")
    @connection.execute("RESET ROLE")
    @connection.execute("REVOKE USAGE ON SEQUENCE admin_support_realtime_grants_id_seq FROM readiness_restricted")
    @connection.execute("SET LOCAL ROLE readiness_restricted")
    assert_unavailable
    @connection.execute("RESET ROLE")
    @connection.execute("GRANT USAGE ON SEQUENCE admin_support_realtime_grants_id_seq TO readiness_restricted")
    @connection.execute("REVOKE UPDATE (admin_moderation_generation) ON sessions FROM readiness_restricted")
    @connection.execute("SET LOCAL ROLE readiness_restricted")
    assert_unavailable
    @connection.execute("RESET ROLE")
    @connection.execute("REVOKE SELECT (version) ON schema_migrations FROM readiness_restricted")
    @connection.transaction(requires_new: true) do
      @connection.execute("SET LOCAL ROLE readiness_restricted")
      assert_unavailable
      raise ActiveRecord::Rollback
    end
  ensure
    @connection.execute("RESET ROLE") if ENV["READINESS_RESTRICTED_ROLE"] == "1"
  end

  test "simulated barrier denies old and incompatible instances and rollback" do
    current_app = Rails.application
    old_app = lambda do |env|
      env["PATH_INFO"] == "/up" ? [ 200, {}, [ "up" ] ] : [ 404, {}, [] ]
    end
    open = false
    selected = "current"
    instances = { "current" => current_app, "old" => old_app }
    barrier = lambda do |env|
      app = instances.fetch(selected)
      ready = Rack::MockRequest.new(app).get(PATH).status == 200
      if open && selected == "current" && ready
        app.call(env)
      else
        [ 503, {}, [] ]
      end
    end
    proxy = Rack::MockRequest.new(barrier)
    assert_equal 503, proxy.get("/up").status
    open = true
    assert_equal 200, proxy.get("/up").status
    selected = "old"
    assert_equal 200, Rack::MockRequest.new(old_app).get("/up").status
    assert_equal 503, proxy.get("/up").status
    selected = "current"
    @connection.execute("ALTER TABLE sessions DROP COLUMN admin_moderation_generation")
    assert_equal 503, proxy.get("/up").status
    selected = "old"
    assert_equal 503, proxy.get("/up").status
  end

  private
    def assert_unavailable
      get PATH
      assert_response :service_unavailable
      assert_empty response.body
      assert_includes response.headers.fetch("Cache-Control"), "no-store"
    end
end
