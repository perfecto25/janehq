# System metric history (`metrics.system` from the agent): kernel counters such
# as interrupts, paging, disk I/O and TCP/UDP/ICMP statistics, and gauges such as
# temperatures, clock offset and open file descriptors.
#
# Counters are handled like the network interface counters (see net_storage.cr):
# each report is diffed against the previous one kept in `sys_last`, and the
# deltas plus the seconds they cover are summed into time buckets, so a rate is
# always `delta / secs` and stays exact after rollup. Gauges keep a sample count,
# sum and peak per bucket (average = sum / n), like the CPU and memory metrics.
#
# Both are keyed by metric *name*, so a new agent metric needs no schema change.
module JaneHQ
  record SysLatest, rates : Hash(String, Float64), gauges : Hash(String, Float64), updated_at : Int64
  record GaugePoint, ts : Int64, avg : Float64, max : Float64

  class Storage
    SYS_1M     = "sys_1m"
    SYS_1H     = "sys_1h"
    SYS_LAST   = "sys_last"
    GAUGE_1M   = "gauge_1m"
    GAUGE_1H   = "gauge_1h"
    GAUGE_LAST = "gauge_last"
    # As NET_MAX_GAP: no rate across a long silence.
    SYS_MAX_GAP = 300_i64

    # Created by schema migration v2.
    private def create_sys_tables(cnn)
      {SYS_1M, SYS_1H}.each do |t|
        cnn.exec <<-SQL
          CREATE TABLE IF NOT EXISTS #{t} (
            agent_id INTEGER NOT NULL,
            name     TEXT NOT NULL,
            ts       INTEGER NOT NULL,
            secs     INTEGER NOT NULL,
            delta    INTEGER NOT NULL,
            PRIMARY KEY (agent_id, name, ts)
          ) WITHOUT ROWID
          SQL
      end
      # `delta`/`secs` are the last interval (secs = 0: no rate yet).
      cnn.exec <<-SQL
        CREATE TABLE IF NOT EXISTS #{SYS_LAST} (
          agent_id INTEGER NOT NULL,
          name     TEXT NOT NULL,
          ts       INTEGER NOT NULL,
          value    INTEGER NOT NULL,
          delta    INTEGER NOT NULL,
          secs     INTEGER NOT NULL,
          PRIMARY KEY (agent_id, name)
        ) WITHOUT ROWID
        SQL
      {GAUGE_1M, GAUGE_1H}.each do |t|
        cnn.exec <<-SQL
          CREATE TABLE IF NOT EXISTS #{t} (
            agent_id INTEGER NOT NULL,
            name     TEXT NOT NULL,
            ts       INTEGER NOT NULL,
            n        INTEGER NOT NULL,
            sum      REAL NOT NULL,
            max      REAL NOT NULL,
            PRIMARY KEY (agent_id, name, ts)
          ) WITHOUT ROWID
          SQL
      end
      cnn.exec <<-SQL
        CREATE TABLE IF NOT EXISTS #{GAUGE_LAST} (
          agent_id INTEGER NOT NULL,
          name     TEXT NOT NULL,
          ts       INTEGER NOT NULL,
          value    REAL NOT NULL,
          PRIMARY KEY (agent_id, name)
        ) WITHOUT ROWID
        SQL
    end

    private def record_sys(cnn, agent_id : Int64, sys : SystemStats, now : Int64)
      prev = {} of String => {Int64, Int64}
      cnn.query "SELECT name, ts, value FROM #{SYS_LAST} WHERE agent_id = ?", agent_id do |rs|
        rs.each { prev[rs.read(String)] = {rs.read(Int64), rs.read(Int64)} }
      end

      bucket = now - now % 60
      sys.counters.each do |name, value|
        secs = 0_i64
        delta = 0_i64
        if p = prev[name]?
          dt = now - p[0]
          next if dt <= 0 # two reports in one second: keep the older baseline
          d = value - p[1]
          # Negative: the counter restarted (reboot). No rate; the new value is the baseline.
          if dt <= SYS_MAX_GAP && d >= 0
            secs, delta = dt, d
            cnn.exec "INSERT INTO #{SYS_1M} (agent_id, name, ts, secs, delta) VALUES (?,?,?,?,?) " \
                     "ON CONFLICT(agent_id, name, ts) DO UPDATE SET secs = secs + excluded.secs, delta = delta + excluded.delta",
              agent_id, name, bucket, secs, delta
          end
        end
        cnn.exec "INSERT OR REPLACE INTO #{SYS_LAST} (agent_id, name, ts, value, delta, secs) VALUES (?,?,?,?,?,?)",
          agent_id, name, now, value, delta, secs
      end
      # Counters the agent no longer reports (a disk was removed) leave the live table.
      (prev.keys - sys.counters.keys).each { |n| cnn.exec "DELETE FROM #{SYS_LAST} WHERE agent_id = ? AND name = ?", agent_id, n }

      sys.gauges.each do |name, v|
        next unless v.finite?
        cnn.exec "INSERT INTO #{GAUGE_1M} (agent_id, name, ts, n, sum, max) VALUES (?,?,?,1,?,?) " \
                 "ON CONFLICT(agent_id, name, ts) DO UPDATE SET n = n + 1, sum = sum + excluded.sum, max = MAX(max, excluded.max)",
          agent_id, name, bucket, v, v
        cnn.exec "INSERT OR REPLACE INTO #{GAUGE_LAST} (agent_id, name, ts, value) VALUES (?,?,?,?)", agent_id, name, now, v
      end
      gone = cnn.query_all("SELECT name FROM #{GAUGE_LAST} WHERE agent_id = ?", agent_id, as: String) - sys.gauges.keys
      gone.each { |n| cnn.exec "DELETE FROM #{GAUGE_LAST} WHERE agent_id = ? AND name = ?", agent_id, n }
    end

    private def rollup_sys(cnn, hour : Int64, minute_cut : Int64, cutoff : Int64)
      from = cnn.scalar("SELECT COALESCE(MAX(ts), 0) FROM #{SYS_1H}").as(Int64)
      cnn.exec <<-SQL, from, hour
        INSERT OR REPLACE INTO #{SYS_1H} (agent_id, name, ts, secs, delta)
        SELECT agent_id, name, ts - ts % 3600, SUM(secs), SUM(delta)
        FROM #{SYS_1M} WHERE ts >= ? AND ts < ?
        GROUP BY agent_id, name, ts - ts % 3600
        SQL
      from = cnn.scalar("SELECT COALESCE(MAX(ts), 0) FROM #{GAUGE_1H}").as(Int64)
      cnn.exec <<-SQL, from, hour
        INSERT OR REPLACE INTO #{GAUGE_1H} (agent_id, name, ts, n, sum, max)
        SELECT agent_id, name, ts - ts % 3600, SUM(n), SUM(sum), MAX(max)
        FROM #{GAUGE_1M} WHERE ts >= ? AND ts < ?
        GROUP BY agent_id, name, ts - ts % 3600
        SQL
      {SYS_1M, GAUGE_1M}.each { |t| cnn.exec "DELETE FROM #{t} WHERE ts < ?", minute_cut }
      {SYS_1H, GAUGE_1H}.each { |t| cnn.exec "DELETE FROM #{t} WHERE ts < ?", cutoff }
    end

    private def sys_tier(from : Int64, to : Int64, max_points : Int32, now : Int64)
      fine = from >= now - MINUTE_RETENTION
      res = fine ? 60_i64 : 3600_i64
      step = (((to - from) // max_points.clamp(1, 5000) + res - 1) // res).clamp(1_i64, Int64::MAX) * res
      {fine, step}
    end

    # Per-second rate of every counter, per bucket, between two unix times.
    # Result: name => [{bucket start, rate}], ordered by time.
    def sys_series(agent_id : Int64, from : Int64, to : Int64, max_points : Int32 = 600,
                   now : Int64 = Time.utc.to_unix) : Hash(String, Array({Int64, Float64}))
      fine, step = sys_tier(from, to, max_points, now)
      out = {} of String => Array({Int64, Float64})
      @db.query <<-SQL, agent_id, from, to do |rs|
        SELECT name, ts - ts % #{step} AS b, SUM(delta) * 1.0 / SUM(secs)
        FROM #{fine ? SYS_1M : SYS_1H} WHERE agent_id = ? AND ts >= ? AND ts <= ?
        GROUP BY name, b HAVING SUM(secs) > 0 ORDER BY b
        SQL
        rs.each do
          name = rs.read(String)
          (out[name] ||= [] of {Int64, Float64}) << {rs.read(Int64), rs.read(Float64)}
        end
      end
      out
    end

    # Average and peak of every gauge per bucket. Same tiers and buckets as sys_series.
    def gauge_series(agent_id : Int64, from : Int64, to : Int64, max_points : Int32 = 600,
                     now : Int64 = Time.utc.to_unix) : Hash(String, Array(GaugePoint))
      fine, step = sys_tier(from, to, max_points, now)
      out = {} of String => Array(GaugePoint)
      @db.query <<-SQL, agent_id, from, to do |rs|
        SELECT name, ts - ts % #{step} AS b, SUM(sum) / SUM(n), MAX(max)
        FROM #{fine ? GAUGE_1M : GAUGE_1H} WHERE agent_id = ? AND ts >= ? AND ts <= ?
        GROUP BY name, b HAVING SUM(n) > 0 ORDER BY b
        SQL
        rs.each do
          name = rs.read(String)
          (out[name] ||= [] of GaugePoint) << GaugePoint.new(rs.read(Int64), rs.read(Float64), rs.read(Float64))
        end
      end
      out
    end

    # Total increase of one counter between two unix times (e.g. OOM kills).
    # Counts only the intervals the agent was seen in; a counter reset or a gap
    # loses its interval, as for rates.
    def sys_total(agent_id : Int64, name : String, from : Int64, to : Int64, now : Int64 = Time.utc.to_unix) : Int64
      table = from >= now - MINUTE_RETENTION ? SYS_1M : SYS_1H
      @db.scalar("SELECT COALESCE(SUM(delta), 0) FROM #{table} WHERE agent_id = ? AND name = ? AND ts >= ? AND ts <= ?",
        agent_id, name, from, to).as(Int64)
    end

    # The latest rates and gauge values as last reported (nil rate: no baseline yet).
    def sys_latest(agent_id : Int64) : SysLatest
      rates = {} of String => Float64
      updated = 0_i64
      @db.query "SELECT name, ts, delta, secs FROM #{SYS_LAST} WHERE agent_id = ?", agent_id do |rs|
        rs.each do
          name, ts, delta, secs = rs.read(String), rs.read(Int64), rs.read(Int64), rs.read(Int64)
          rates[name] = delta / secs.to_f if secs > 0
          updated = ts if ts > updated
        end
      end
      gauges = {} of String => Float64
      @db.query "SELECT name, ts, value FROM #{GAUGE_LAST} WHERE agent_id = ?", agent_id do |rs|
        rs.each do
          name, ts, value = rs.read(String), rs.read(Int64), rs.read(Float64)
          gauges[name] = value
          updated = ts if ts > updated
        end
      end
      SysLatest.new(rates, gauges, updated)
    end
  end
end
