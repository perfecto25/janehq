# Filesystem usage history (percent used per mount), for the Dashboards page.
#
# The agent has no mount list in its metrics: each monitored filesystem arrives
# as a "Filesystem <mount>" check whose `current` is "45%" when the check is
# percent-based (byte-based checks carry a size and are skipped). Each report's
# percentage is stored as a gauge named `df.<mount>` in the existing gauge_1m /
# gauge_1h tables, so it gets the same rollup and retention with no schema change.
# It is deliberately NOT written to gauge_last, which record_sys prunes against
# the agent's own gauge list.
module JaneHQ
  class Storage
    FS_PREFIX = "df."

    private def record_fs(cnn, agent_id : Int64, checks : Array(Check), now : Int64)
      bucket = now - now % 60
      checks.each do |c|
        next unless m = c.name.match(/\AFilesystem (\S+)\z/)
        next unless c.current.ends_with?('%')
        next unless v = c.current.chomp('%').to_f?
        cnn.exec "INSERT INTO #{GAUGE_1M} (agent_id, name, ts, n, sum, max) VALUES (?,?,?,1,?,?) " \
                 "ON CONFLICT(agent_id, name, ts) DO UPDATE SET n = n + 1, sum = sum + excluded.sum, max = MAX(max, excluded.max)",
          agent_id, "#{FS_PREFIX}#{m[1]}", bucket, v, v
      end
    end

    # Percent used per mount between two unix times: mount => points (average
    # and peak per bucket). Same tiers and buckets as gauge_series.
    def fs_series(agent_id : Int64, from : Int64, to : Int64, max_points : Int32 = 300,
                  now : Int64 = Time.utc.to_unix) : Hash(String, Array(GaugePoint))
      fine, step = sys_tier(from, to, max_points, now)
      out = {} of String => Array(GaugePoint)
      @db.query <<-SQL, agent_id, from, to do |rs|
        SELECT name, ts - ts % #{step} AS b, SUM(sum) / SUM(n), MAX(max)
        FROM #{fine ? GAUGE_1M : GAUGE_1H} WHERE agent_id = ? AND ts >= ? AND ts <= ? AND name LIKE 'df.%'
        GROUP BY name, b HAVING SUM(n) > 0 ORDER BY b
        SQL
        rs.each do
          name = rs.read(String)[FS_PREFIX.size..]
          (out[name] ||= [] of GaugePoint) << GaugePoint.new(rs.read(Int64), rs.read(Float64), rs.read(Float64))
        end
      end
      out
    end
  end
end
