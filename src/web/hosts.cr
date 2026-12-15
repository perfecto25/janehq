module JaneHQ
  module Web
    # Admin > Hosts: every known host in a table, with Ignore (mute all
    # notifications/alerts for it) and Delete (remove it and its history).
    def self.define_host_routes
      get "/hosts" do |env|
        agents = storage.all_agents.sort_by(&.hostname.downcase)
        now = Time.utc.to_unix
        stale_after = config.stale_after
        render "src/web/views/hosts.ecr", "src/web/views/layout.ecr"
      end

      # `ignored=1` mutes the host, `ignored=0` un-mutes it.
      post "/hosts/:hostname/ignore" do |env|
        hostname = env.params.url["hostname"]
        halt env, 404, "Unknown host" if storage.agent_by_hostname(hostname).nil?
        storage.set_host_ignored(hostname, env.params.body["ignored"]? == "1")
        env.redirect "/hosts"
      end

      post "/hosts/:hostname/delete" do |env|
        storage.delete_host(env.params.url["hostname"])
        env.redirect "/hosts"
      end
    end
  end
end
