class AdminSupportSchemaReadiness
  MIGRATION_VERSION = "20261215130000".freeze

  def self.ready?
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      ActiveRecord::Base.uncached do
        return false unless connection.select_value(
          "SELECT EXISTS (SELECT 1 FROM schema_migrations WHERE version = #{connection.quote(MIGRATION_VERSION)})",
          "Admin support schema readiness"
        )

        connection.select_value(<<~SQL, "Admin support schema readiness") == true
        WITH relations AS (
          SELECT to_regclass('sessions') AS sessions,
                 to_regclass('conversations') AS conversations,
                 to_regclass('admin_support_realtime_grants') AS grants
        ), expected_columns(name, type_name) AS (
          VALUES ('id', 'bigint'), ('session_id', 'bigint'), ('conversation_id', 'bigint'),
                 ('generation', 'bigint'), ('expires_at', 'timestamp without time zone'),
                 ('created_at', 'timestamp without time zone'), ('updated_at', 'timestamp without time zone')
        )
        SELECT COALESCE(
          EXISTS (
            SELECT 1 FROM pg_attribute a
            JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
            WHERE a.attrelid = r.sessions AND a.attname = 'admin_moderation_generation'
              AND a.atttypid = 'bigint'::regtype AND a.attnotnull AND NOT a.attisdropped
              AND pg_get_expr(d.adbin, d.adrelid) = '0'
          )
          AND (SELECT count(*) = 7 FROM expected_columns e
            JOIN pg_attribute a ON a.attrelid = r.grants AND a.attname = e.name
            WHERE a.atttypid = to_regtype(e.type_name) AND a.attnotnull AND NOT a.attisdropped)
          AND EXISTS (
            SELECT 1 FROM pg_constraint c
            WHERE c.conrelid = r.grants AND c.contype = 'p' AND c.convalidated
              AND c.conkey = ARRAY[(SELECT attnum FROM pg_attribute WHERE attrelid = r.grants AND attname = 'id')]::smallint[]
          )
          AND (SELECT count(*) = 2 FROM (
            SELECT c.confrelid FROM pg_constraint c
            WHERE c.conrelid = r.grants AND c.contype = 'f' AND c.convalidated AND c.confdeltype = 'c'
              AND (
                (c.confrelid = r.sessions AND c.conkey = ARRAY[(SELECT attnum FROM pg_attribute WHERE attrelid = r.grants AND attname = 'session_id')]::smallint[])
                OR
                (c.confrelid = r.conversations AND c.conkey = ARRAY[(SELECT attnum FROM pg_attribute WHERE attrelid = r.grants AND attname = 'conversation_id')]::smallint[])
              )
              AND c.confkey = ARRAY[(SELECT attnum FROM pg_attribute WHERE attrelid = c.confrelid AND attname = 'id')]::smallint[]
            GROUP BY c.confrelid
          ) verified_foreign_keys)
          AND EXISTS (
            SELECT 1 FROM pg_index i
            WHERE i.indrelid = r.grants AND i.indisunique AND i.indisvalid AND i.indisready
              AND i.indpred IS NULL AND i.indexprs IS NULL AND i.indnkeyatts = 2
              AND i.indkey[0] = (SELECT attnum FROM pg_attribute WHERE attrelid = r.grants AND attname = 'session_id')
              AND i.indkey[1] = (SELECT attnum FROM pg_attribute WHERE attrelid = r.grants AND attname = 'conversation_id')
          )
          AND (SELECT count(*) = 2 FROM (
            SELECT a.attname FROM pg_index i
            JOIN pg_attribute a ON a.attrelid = r.grants AND a.attnum = i.indkey[0]
            WHERE i.indrelid = r.grants AND i.indisvalid AND i.indisready
              AND i.indpred IS NULL AND i.indexprs IS NULL AND a.attname IN ('conversation_id', 'expires_at')
            GROUP BY a.attname
          ) verified_indexes)
          AND has_column_privilege(r.sessions, 'admin_moderation_generation', 'SELECT')
          AND has_column_privilege(r.sessions, 'admin_moderation_generation', 'UPDATE')
          AND (SELECT bool_and(has_column_privilege(r.grants, e.name, 'SELECT')) FROM expected_columns e)
          AND (SELECT bool_and(has_column_privilege(r.grants, e.name, 'INSERT')) FROM expected_columns e WHERE e.name <> 'id')
          AND (SELECT bool_and(has_column_privilege(r.grants, name, 'UPDATE'))
               FROM (VALUES ('generation'), ('expires_at'), ('updated_at')) AS writable(name))
          AND has_sequence_privilege(pg_get_serial_sequence('admin_support_realtime_grants', 'id'), 'USAGE'),
          false
        )
        FROM relations r
        SQL
      end
    end
  rescue ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionTimeoutError
    Rails.logger.error("admin_support_schema_readiness.unavailable")
    false
  end
end
