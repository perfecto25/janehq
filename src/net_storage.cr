# Network interface history. Agents send raw, ever-growing kernel counters per
# interface (`Metrics#interfaces`); each report is diffed against the previous
# one kept in `net_last`, and the differences are folded into time buckets.
#
# A bucket stores the summed counter deltas plus the seconds they cover
# (`secs`), so a rate is always `delta / secs` — exact at any rollup level, and
# summing rates across interfaces stays correct when they report unevenly.
module JaneHQ
  # Per-second rates, in NET_COLS order. Used for both series points and the
  # latest per-interface sample.
  record NetPoint, ts : Int64, rates : Array(Float64)

  # The latest sample of one interface. `rates` is nil until two reports have
  # been seen (or after a counter reset).
  record NetIfaceRecord, name : String, operstate : String, mtu : Int32,
    speed_mbps : Int32?, updated_at : Int64, rates : Array(Float64)?

  class Storage
    NET_1M   = "net_1m"
    NET_1H   = "net_1h"
    NET_LAST = "net_last"
    NET_COLS = %w(rx_bytes tx_bytes rx_packets tx_packets rx_multicast rx_errors tx_errors rx_dropped tx_dropped)
    # Two reports further apart than this (agent stopped, host offline) yield
    # no rate: the traffic happened somewhere in the gap, not in one bucket.
    NET_MAX_GAP = 300_i64

    private def migrate_net!
      {NET_1M, NET_1H}.each do |t|
        @db.exec <<-SQL
          CREATE TABLE IF NOT EXISTS #{t} (
            agent_id INTEGER NOT NULL,
            iface    TEXT NOT NULL,
            ts       INTEGER NOT NULL,
            secs     INTEGER NOT NULL,
            #{NET_COLS.map { |c| "#{c} INTEGER NOT NULL" }.join(", ")},
            PRIMARY KEY (agent_id, iface, ts)
          ) WITHOUT ROWID
          SQL
      end
      # `d_*` and `secs` are the last report's deltas (secs = 0: no rate yet).
      @db.exec <<-SQL
        CREATE TABLE IF NOT EXISTS #{NET_LAST} (
          agent_id   INTEGER NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
          iface      TEXT NOT NULL,
          ts         INTEGER NOT NULL,
          operstate  TEXT NOT NULL,
          mtu        INTEGER NOT NULL,
          speed_mbps INTEGER,
          secs       INTEGER NOT NULL,
          #{NET_COLS.map { |c| "#{c} INTEGER NOT NULL, d_#{c} INTEGER NOT NULL" }.join(", ")},
          PRIMARY KEY (agent_id, iface)
        ) WITHOUT ROWID
        SQL
    end

    UPSERT_NET_SQL = <<-SQL
      INSERT INTO #{NET_1M} (agent_id, iface, ts, secs, #{NET_COLS.join(", ")})
      VALUES (?,?,?,?,#{(["?"] * NET_COLS.size).join(",")})
      ON CONFLICT(agent_id, iface, ts) DO UPDATE SET
        secs = secs + excluded.secs,
        #{NET_COLS.map { |c| "#{c} = #{c} + excluded.#{c}" }.join(", ")}
      SQL

    UPSERT_NET_LAST_SQL = <<-SQL
      INSERT OR REPLACE INTO #{NET_LAST}
        (agent_id, iface, ts, operstate, mtu, speed_mbps, secs, #{NET_COLS.join(", ")}, #{NET_COLS.map { |c| "d_#{c}" }.join(", ")})
      VALUES (?,?,?,?,?,?,?,#{(["?"] * (NET_COLS.size * 2)).join(",")})
      SQL

    private def record_net(cnn, agent_id : Int64, ifaces : Array(NetIface), now : Int64)
      prev = {} of String => {Int64, Array(Int64)}
      cnn.query "SELECT iface, ts, #{NET_COLS.join(", ")} FROM #{NET_LAST} WHERE agent_id = ?", agent_id do |rs|
        rs.each do
          name = rs.read(String)
          ts = rs.read(Int64)
          prev[name] = {ts, NET_COLS.map { rs.read(Int64) }}
        end
      end

      ifaces.each do |i|
        cur = i.counters.to_a
        secs = 0_i64
        deltas = Array.new(NET_COLS.size, 0_i64)
        if p = prev[i.name]?
          dt = now - p[0]
          next if dt <= 0 # two reports in one second: keep the older baseline
          d = cur.zip(p[1]).map { |(a, b)| a - b }
          # A negative delta means the counters restarted (reboot, driver
          # reload): no rate this time, the new values become the baseline.
          if dt <= NET_MAX_GAP && d.all?(&.>= 0)
            secs, deltas = dt, d
            args = [agent_id, i.name, now - now % 60, secs] of DB::Any
            deltas.each { |v| args << v }
            cnn.exec UPSERT_NET_SQL, args: args
          end
        end
        args = [agent_id, i.name, now, i.operstate, i.mtu.to_i64, i.speed_mbps.try(&.to_i64), secs] of DB::Any
        cur.each { |v| args << v }
        deltas.each { |v| args << v }
        cnn.exec UPSERT_NET_LAST_SQL, args: args
      end

      # Interfaces that are gone (container stopped, NIC removed) leave the
      # live table; their history stays in the buckets.
      gone = prev.keys - ifaces.map(&.name)
      gone.each { |n| cnn.exec "DELETE FROM #{NET_LAST} WHERE agent_id = ? AND iface = ?", agent_id, n }
    end

    # Same tiers and retention as the host metrics; called from rollup_metrics!.
    private def rollup_net(cnn, hour : Int64, minute_cut : Int64, cutoff : Int64)
      from = cnn.scalar("SELECT COALESCE(MAX(ts), 0) FROM #{NET_1H}").as(Int64)
      sums = NET_COLS.map { |c| "SUM(#{c})" }.join(", ")
      cnn.exec <<-SQL, from, hour
        INSERT OR REPLACE INTO #{NET_1H} (agent_id, iface, ts, secs, #{NET_COLS.join(", ")})
        SELECT agent_id, iface, ts - ts % 3600, SUM(secs), #{sums}
        FROM #{NET_1M} WHERE ts >= ? AND ts < ?
        GROUP BY agent_id, iface, ts - ts % 3600
        SQL
      cnn.exec "DELETE FROM #{NET_1M} WHERE ts < ?", minute_cut
      cnn.exec "DELETE FROM #{NET_1H} WHERE ts < ?", cutoff
    end

    # Rates per bucket between two unix times for one interface, or summed over
    # all of them when `iface` is nil. Tier and bucket width as metric_series.
    def net_series(agent_id : Int64, from : Int64, to : Int64, iface : String? = nil,
                   max_points : Int32 = 600, now : Int64 = Time.utc.to_unix) : Array(NetPoint)
      fine = from >= now - MINUTE_RETENTION
      table, res = fine ? {NET_1M, 60_i64} : {NET_1H, 3600_i64}
      step = (((to - from) // max_points.clamp(1, 5000) + res - 1) // res).clamp(1_i64, Int64::MAX) * res
      # Inner query: one rate per interface and bucket; outer: sum interfaces.
      inner_sums = NET_COLS.map { |c| "SUM(#{c}) AS #{c}" }.join(", ")
      outer = NET_COLS.map { |c| "SUM(#{c} * 1.0 / secs)" }.join(", ")
      args = [agent_id, from, to] of DB::Any
      args << iface if iface
      points = [] of NetPoint
      @db.query <<-SQL, args: args do |rs|
        SELECT b, #{outer} FROM (
          SELECT ts - ts % #{step} AS b, iface, SUM(secs) AS secs, #{inner_sums}
          FROM #{table} WHERE agent_id = ? AND ts >= ? AND ts <= ?#{iface ? " AND iface = ?" : ""}
          GROUP BY b, iface HAVING SUM(secs) > 0
        ) GROUP BY b ORDER BY b
        SQL
        rs.each do
          t = rs.read(Int64)
          points << NetPoint.new(t, NET_COLS.map { rs.read(Float64) })
        end
      end
      points
    end

    # Every interface with history between two unix times, plus the ones the
    # agent reports now — the choices of the metrics page's interface picker.
    def net_iface_names(agent_id : Int64, from : Int64, to : Int64, now : Int64 = Time.utc.to_unix) : Array(String)
      table = from >= now - MINUTE_RETENTION ? NET_1M : NET_1H
      @db.query_all(<<-SQL, agent_id, from, to, agent_id, as: String)
        SELECT iface FROM #{table} WHERE agent_id = ? AND ts >= ? AND ts <= ?
        UNION SELECT iface FROM #{NET_LAST} WHERE agent_id = ?
        ORDER BY 1
        SQL
    end

    # Interfaces as last reported by the agent, by name.
    def net_interfaces(agent_id : Int64) : Array(NetIfaceRecord)
      list = [] of NetIfaceRecord
      @db.query "SELECT iface, operstate, mtu, speed_mbps, ts, secs, #{NET_COLS.map { |c| "d_#{c}" }.join(", ")} " \
                "FROM #{NET_LAST} WHERE agent_id = ? ORDER BY iface", agent_id do |rs|
        rs.each do
          name, state, mtu, speed, ts, secs = rs.read(String), rs.read(String), rs.read(Int64), rs.read(Int64?), rs.read(Int64), rs.read(Int64)
          d = NET_COLS.map { rs.read(Int64) }
          list << NetIfaceRecord.new(name, state, mtu.to_i32, speed.try(&.to_i32), ts,
            secs > 0 ? d.map { |v| v / secs.to_f } : nil)
        end
      end
      list
    end
  end
end
