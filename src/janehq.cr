require "log"
require "./config"
require "./bootstrap"
require "./storage"
require "./ago"
require "./ingest/tcp_server"
require "./ingest/udp_server"
require "./alerts/notifier"
require "./web/server"

# JaneHQ — admin console + alerting server for the Jane monitoring agent.
#
# Runs two listeners in one process:
#   * the msgpack ingest servers (TCP default :25900, UDP default :25901) for agent reports, and
#   * the Kemal web console (default :80) with an admin login + dashboard.
module JaneHQ
  {% begin %}
  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify.downcase }}
  {% end %}

  # Cache-busting token appended to /public asset URLs. Kemal's
  # StaticFileHandler only sends ETag/Last-Modified, so browsers happily serve
  # a stale app.css after a rebuild; this changes on every server start.
  ASSET_VERSION = Time.utc.to_unix.to_s

  # The topbar logo, embedded at compile time and inlined into the page by
  # layout.ecr rather than linked as an <img>: inline, its bow and "Jane" paths
  # (fill:currentColor) take the topbar's text colour, while the "HQ" keeps the
  # brand red. The file's XML prolog and Inkscape comment are dropped — they are
  # not valid inside an HTML document.
  LOGO_SVG = {{ read_file("#{__DIR__}/../public/logo.svg") }}.sub(/\A.*?<svg/m, "<svg")

  # `janehq migrate`          apply pending schema migrations and exit
  # `janehq migrate status`   list applied/pending migrations (changes nothing)
  # Normal startup also applies pending migrations, so this is for doing the
  # upgrade ahead of a restart (or checking what a new build will change).
  def self.migrate_command(config : Config, args : Array(String)) : Int32
    if args.first? == "status"
      unless File.exists?(config.db_path)
        puts "no database at #{config.db_path} yet (it is created on first start)"
        return 0
      end
      storage = Storage.new(config.db_path, migrate: false)
      puts "database: #{config.db_path}"
      storage.migration_status.each do |m|
        applied = m.applied_at.try { |t| "applied #{Time.unix(t).to_s("%Y-%m-%d %H:%M:%S")} UTC" } || "PENDING"
        puts "  v#{m.version}  #{m.name}  [#{applied}]"
      end
      storage.close
      return 0
    elsif args.first?
      STDERR.puts "usage: janehq migrate [status]"
      return 2
    end
    Log.setup(::Log::Severity::Info)
    storage = Storage.new(config.db_path)
    puts "database #{config.db_path} is at schema v#{storage.schema_version}"
    storage.close
    0
  end

  def self.run
    config = Config.from_env
    if ARGV.first? == "migrate"
      exit migrate_command(config, ARGV[1..])
    end
    # Debug applies to JaneHQ's own sources only: the db driver's debug log would
    # dump every query with its arguments (e.g. password hashes).
    Log.setup do |c|
      backend = ::Log::IOBackend.new
      c.bind "*", ::Log::Severity::Info, backend
      if config.debug?
        {"janehq", "web", "ingest"}.each { |src| c.bind "#{src}.*", ::Log::Severity::Debug, backend }
        c.bind "janehq", ::Log::Severity::Debug, backend
        c.bind "web", ::Log::Severity::Debug, backend
        c.bind "ingest", ::Log::Severity::Debug, backend
      end
    end
    if Config.parse_debug_level(ENV["JANEHQ_DEBUG_LEVEL"]?).nil?
      Log.for("janehq").warn { "JANEHQ_DEBUG_LEVEL must be `info` or `debug`; using info" }
    end
    Log.for("janehq").debug { "debug logging on: web requests and ingested reports are logged in detail" }
    if Config.parse_retention(ENV["JANEHQ_METRICS_RETENTION"]?).nil?
      Log.for("janehq").warn { "JANEHQ_METRICS_RETENTION must be a positive number of days; using #{Config::DEFAULT_METRICS_RETENTION_DAYS}" }
    end
    storage = Storage.new(config.db_path)
    bootstrap_users(config, storage)
    if config.google_partial?
      Log.for("janehq").warn { "Google sign-in is DISABLED: JANEHQ_GOOGLE_CLIENT_ID, JANEHQ_GOOGLE_CLIENT_SECRET and JANEHQ_GOOGLE_DOMAIN must all be set" }
    end

    writer = IngestWriter.new(storage)
    ingest = IngestServer.new(writer, port: config.tcp_ingest_port)
    spawn ingest.listen
    udp_ingest = UdpIngestServer.new(writer, port: config.udp_ingest_port)
    spawn udp_ingest.listen

    notifier = Notifier.new(storage, config.stale_after, base_url: config.base_url, batch_window: Notifier::BATCH_WINDOW)
    spawn notifier.run

    # Hourly rollups + minute-tier pruning of the metric time series.
    spawn do
      loop do
        begin
          storage.rollup_metrics!(retention_days: config.metrics_retention_days)
        rescue ex
          Log.for("janehq").error(exception: ex) { "metric rollup failed" }
        end
        sleep 5.minutes
      end
    end

    Web.configure(config, storage)

    Log.for("janehq").info { "console on :#{config.web_port} (JANEHQ_UI_PORT)" }
    Kemal.config.port = config.web_port
    Kemal.run
  end
end
