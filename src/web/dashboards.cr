module JaneHQ
  module Web
    # What the Dashboards page can chart across hosts: key, label.
    DASH_RESOURCES = [{"disk", "Disk Usage"}, {"cpu", "CPU"}, {"memory", "Memory"}, {"network", "Network I/O"}]
    DASH_RANGES    = [{1, "Last 24 hours"}, {7, "Last 7 days"}, {30, "Last 30 days"}, {90, "Last 90 days"}]

    record DashSample, ts : Int64, avg : Float64, max : Float64
    record NetSample, ts : Int64, rx : Float64, tx : Float64 # Mb/s
    # One chart: the host it belongs to, a caption (mount, or the resource), a one-line summary, the SVG.
    record DashCard, host : String, title : String, summary : String, svg : String

    # Cards for one host and resource. For disk, one per mount (limited to `mount`
    # when given); the other resources have a single chart per host.
    def self.dash_cards(resource : String, agent : AgentRecord, from : Int64, to : Int64,
                        now : Int64, mount : String?) : Array(DashCard)
      gap = {(to - from) // 200, 180_i64}.max
      case resource
      when "cpu", "memory"
        cpu = resource == "cpu"
        pts = storage.metric_series(agent.id, from, to, max_points: 300, now: now)
        return [] of DashCard if pts.empty?
        avg_g = ->(p : MetricPoint) { (cpu ? p.cpu_avg : p.mem_avg).as(Float64?) }
        max_g = ->(p : MetricPoint) { (cpu ? p.cpu_max : p.mem_max).as(Float64?) }
        avg = pts.sum { |p| avg_g.call(p).not_nil! } / pts.size
        peak = pts.max_of { |p| max_g.call(p).not_nil! }
        [DashCard.new(agent.hostname, cpu ? "CPU usage" : "Memory usage",
          "avg #{avg.round(1)}% · peak #{peak.round(1)}%",
          metric_chart(pts, from, to, [{"l-max", "Peak", max_g}, {"l-avg", "Average", avg_g}], 100.0, "%", gap))]
      when "network"
        pts = storage.net_series(agent.id, from, to, max_points: 300, now: now).map do |p|
          NetSample.new(p.ts, p.rates[0] * 8 / 1_000_000, p.rates[1] * 8 / 1_000_000)
        end
        return [] of DashCard if pts.empty?
        ymax = {pts.max_of { |p| {p.rx, p.tx}.max }.ceil, 1.0}.max
        [DashCard.new(agent.hostname, "Network I/O",
          "peak in #{pts.max_of(&.rx).round(2)} · out #{pts.max_of(&.tx).round(2)} Mb/s",
          metric_chart(pts, from, to, [{"l-5", "Out", ->(p : NetSample) { p.tx.as(Float64?) }},
                                       {"l-1", "In", ->(p : NetSample) { p.rx.as(Float64?) }}], ymax, "", gap))]
      else
        storage.fs_series(agent.id, from, to, max_points: 300, now: now).compact_map do |name, pts|
          next if mount && name != mount
          samples = pts.map { |p| DashSample.new(p.ts, p.avg, p.max) }
          DashCard.new(agent.hostname, name,
            "avg #{(samples.sum(&.avg) / samples.size).round(1)}% · peak #{samples.max_of(&.max).round(1)}%",
            metric_chart(samples, from, to, [{"l-max", "Peak", ->(p : DashSample) { p.max.as(Float64?) }},
                                             {"l-avg", "Average", ->(p : DashSample) { p.avg.as(Float64?) }}], 100.0, "%", gap))
        end.sort_by(&.title)
      end
    end

    SAVED_DASH_KEY = "saved_dashboards"
    DEFAULT_DASH_KEY = "default_dashboard"
    DASH_PARAMS      = %w(resource host group mount range)

    # A user's saved dashboards: name => query string ("resource=disk&group=3...").
    def self.saved_dashboards(user : String) : Hash(String, String)
      return {} of String => String if user.empty?
      raw = storage.pref(user, SAVED_DASH_KEY) || return {} of String => String
      Hash(String, String).from_json(raw)
    rescue JSON::ParseException
      {} of String => String
    end

    def self.define_dashboards_routes
      post "/dashboards/save" do |env|
        user = env.session.string?("user") || ""
        name = (env.params.body["name"]? || "").strip
        halt env, status_code: 400, response: "Name required" if name.empty? || user.empty?
        query = URI::Params.build do |b|
          DASH_PARAMS.each do |k|
            v = (env.params.body[k]? || "").strip
            b.add k, v unless v.empty?
          end
        end
        all = saved_dashboards(user)
        name = name[0, 60]
        all[name] = query
        storage.set_pref(user, SAVED_DASH_KEY, all.to_json)
        if env.params.body["default"]? == "1"
          storage.set_pref(user, DEFAULT_DASH_KEY, name)
        elsif storage.pref(user, DEFAULT_DASH_KEY) == name
          storage.set_pref(user, DEFAULT_DASH_KEY, "") # unchecked on re-save: no longer default
        end
        env.redirect "/dashboards?#{query}"
      end

      post "/dashboards/delete" do |env|
        user = env.session.string?("user") || ""
        all = saved_dashboards(user)
        name = (env.params.body["name"]? || "").strip
        all.delete(name)
        unless user.empty?
          storage.set_pref(user, SAVED_DASH_KEY, all.to_json)
          storage.set_pref(user, DEFAULT_DASH_KEY, "") if storage.pref(user, DEFAULT_DASH_KEY) == name
        end
        env.redirect "/dashboards"
      end

      get "/dashboards" do |env|
        q = env.params.query
        user = env.session.string?("user") || ""
        # Entering with no picks loads the user's default dashboard, if they set one.
        if DASH_PARAMS.none? { |k| q.has_key?(k) } && !user.empty?
          if (dn = storage.pref(user, DEFAULT_DASH_KEY).presence) && (dq = saved_dashboards(user)[dn]?)
            next env.redirect "/dashboards?#{dq}"
          end
        end
        resource = q["resource"]? || "disk"
        resource = "disk" unless DASH_RESOURCES.any? { |(k, _)| k == resource }
        agents = storage.all_agents.sort_by(&.hostname.downcase)
        groups = storage.all_groups
        agent = q["host"]?.try { |hn| agents.find { |a| a.hostname == hn } }
        group = q["group"]?.try(&.to_i64?).try { |id| groups.find { |g| g.id == id } } || storage.default_group
        range = q["range"]?.try(&.to_i?) || 1
        range = 1 unless DASH_RANGES.any? { |(d, _)| d == range }
        # A picked host wins over the host group; the default group is every host.
        hosts = agent ? [agent] : storage.agents_in_group(group).sort_by(&.hostname.downcase)
        now = Time.utc.to_unix
        from = now - range.to_i64 * 86_400
        mount_sel = q["mount"]?.try(&.strip).presence
        cards = hosts.flat_map { |a| dash_cards(resource, a, from, now, now, nil) }
        mounts = resource == "disk" ? cards.map(&.title).uniq!.sort! : [] of String
        mount_sel = nil unless mount_sel && mounts.includes?(mount_sel)
        cards = cards.select { |c| c.title == mount_sel } if mount_sel
        by_host = cards.group_by(&.host)
        saved = saved_dashboards(user)
        default_name = storage.pref(user, DEFAULT_DASH_KEY).presence
        # The current view as a canonical query, to mark a matching saved dashboard.
        cur_query = URI::Params.build do |b|
          b.add "resource", resource
          b.add "host", agent.hostname if agent
          b.add "group", group.id.to_s
          b.add "mount", mount_sel.not_nil! if mount_sel
          b.add "range", range.to_s
        end
        saved_sel = saved.find { |_, qs| URI::Params.parse(qs).to_h == URI::Params.parse(cur_query).to_h }.try(&.[0])
        render "src/web/views/dashboards.ecr", "src/web/views/layout.ecr"
      end
    end
  end
end
