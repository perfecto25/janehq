require "log"

module JaneHQ
  # Versioned schema migrations. The database records which versions have been
  # applied in `schema_migrations`; on open, Storage applies every newer one in
  # order, so an existing database upgrades in place and keeps its data.
  #
  # ADDING A MIGRATION (for a future feature):
  #   1. Append `{N, "short name"}` to Storage::MIGRATIONS (N = previous + 1).
  #   2. Add a `when N` branch in `apply_migration` with the DDL/data changes,
  #      using the supplied connection (it runs in one transaction together with
  #      the version bookkeeping, so a failure leaves the DB at the old version).
  #   3. Never edit or reorder a released migration; fix forward with a new one.
  #   4. Add a spec that upgrades an old-shaped database (see spec "migrations").
  #
  # Safety: before applying anything to a database that already holds data, a
  # consistent copy is written next to it (`<db>.pre-v<from>-<timestamp>.bak`,
  # via VACUUM INTO). Backups are never deleted by JaneHQ. Set
  # JANEHQ_MIGRATION_BACKUP=false to skip them (e.g. a multi-GB database where
  # you have your own snapshots). A database newer than this binary is refused
  # rather than risk running old code against a newer schema.
  class Storage
    # {version, name}. Version 1 is the baseline: the pre-versioning set of
    # idempotent CREATE/ALTER steps, so databases from before this system (no
    # schema_migrations table) are adopted as v1 without losing anything.
    MIGRATIONS = [
      {1_i64, "baseline schema"},
      {2_i64, "system metrics (counters and gauges)"},
    ]

    MigrationLog = ::Log.for("migrations")

    record MigrationStatus, version : Int64, name : String, applied_at : Int64?

    def self.latest_schema_version : Int64
      MIGRATIONS.last[0]
    end

    # Highest applied version (0 = none recorded, i.e. new or pre-versioning DB).
    def schema_version : Int64
      return 0_i64 unless table_exists?("schema_migrations")
      @db.scalar("SELECT COALESCE(MAX(version), 0) FROM schema_migrations").as(Int64)
    end

    # Every known migration with when it was applied (nil = pending).
    def migration_status : Array(MigrationStatus)
      applied = {} of Int64 => Int64
      if table_exists?("schema_migrations")
        @db.query("SELECT version, applied_at FROM schema_migrations") do |rs|
          rs.each { applied[rs.read(Int64)] = rs.read(Int64) }
        end
      end
      MIGRATIONS.map { |(v, n)| MigrationStatus.new(v, n, applied[v]?) }
    end

    private def table_exists?(name : String) : Bool
      @db.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?", name).as(Int64) > 0
    end

    # Apply pending migrations. Returns the versions applied (empty = up to date).
    private def run_migrations!(backup : Bool) : Array(Int64)
      had_data = table_exists?("agents") || table_exists?("users")
      current = schema_version
      latest = Storage.latest_schema_version
      if current > latest
        raise "database schema is v#{current} but this JaneHQ only knows up to v#{latest}; " \
              "upgrade JaneHQ (refusing to run an older binary against a newer database)"
      end

      pending = MIGRATIONS.select { |(v, _)| v > current }
      return [] of Int64 if pending.empty?

      backup_before_migrating(current) if backup && had_data

      @db.exec <<-SQL
        CREATE TABLE IF NOT EXISTS schema_migrations (
          version    INTEGER PRIMARY KEY,
          name       TEXT NOT NULL,
          applied_at INTEGER NOT NULL
        )
        SQL

      pending.map do |(version, name)|
        MigrationLog.info { "applying migration v#{version}: #{name}" }
        if version == 1
          # The baseline goes through the pool (its helpers use @db directly) and
          # is idempotent, so it needs no surrounding transaction.
          apply_baseline!
          record_migration(@db, version, name)
        else
          @db.transaction do |tx|
            apply_migration(version, tx.connection)
            record_migration(tx.connection, version, name)
          end
        end
        version
      end
    end

    private def record_migration(db, version : Int64, name : String)
      db.exec "INSERT INTO schema_migrations (version, name, applied_at) VALUES (?,?,?)",
        version, name, Time.utc.to_unix
    end

    # Consistent snapshot of the live DB (safe in WAL mode, does not block readers).
    private def backup_before_migrating(from : Int64)
      path = "#{@db_path}.pre-v#{from}-#{Time.utc.to_s("%Y%m%d-%H%M%S")}.bak"
      MigrationLog.info { "backing up database to #{path} before migrating" }
      @db.exec "VACUUM INTO ?", path
    end

    # Migrations after the baseline. `cnn` is inside a transaction.
    private def apply_migration(version : Int64, cnn : DB::Connection)
      case version
      when 2
        create_sys_tables(cnn)
      else
        raise "no implementation for migration v#{version}"
      end
    end

    private def apply_baseline!
      migrate!
      migrate_metrics!
      migrate_net!
      migrate_hosts!
      migrate_procs!
      migrate_procs_history!
      migrate_prefs!
      migrate_users!
    end
  end
end
