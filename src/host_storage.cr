# Admin > Hosts: ignoring a host (no notifications/alerts) and removing it.
module JaneHQ
  class Storage
    private def migrate_hosts!
      cols = [] of String
      @db.query "PRAGMA table_info(agents)" do |rs|
        rs.each do
          rs.read(Int64)
          cols << rs.read(String)
          rs.read(String)
          rs.read(Int64)
          rs.read(String?)
          rs.read(Int64)
        end
      end
      @db.exec "ALTER TABLE agents ADD COLUMN ignored INTEGER NOT NULL DEFAULT 0" unless cols.includes?("ignored")
    end

    # Ignored hosts are skipped by the notifier. The flag lives on the agent
    # row, so it survives the host's reports (the upsert does not touch it).
    def set_host_ignored(hostname : String, ignored : Bool)
      @db.exec "UPDATE agents SET ignored = ? WHERE hostname = ?", ignored ? 1 : 0, hostname
    end

    # Remove a host and everything stored about it. Foreign keys are not
    # enforced (no PRAGMA foreign_keys), so every dependent table is cleaned by
    # hand. If the agent is still running it re-registers on its next report,
    # as a new host with no history.
    def delete_host(hostname : String)
      @db.transaction do |tx|
        cnn = tx.connection
        id = cnn.query_one?("SELECT id FROM agents WHERE hostname = ?", hostname, as: Int64)
        next if id.nil?

        {"checks", "agent_procs", PROCS_HISTORY, METRICS_1M, METRICS_1H, NET_1M, NET_1H, NET_LAST,
         SYS_1M, SYS_1H, SYS_LAST, GAUGE_1M, GAUGE_1H, GAUGE_LAST}.each do |t|
          cnn.exec "DELETE FROM #{t} WHERE agent_id = ?", id
        end
        {"alert_acks", "alert_state", "host_group_members"}.each do |t|
          cnn.exec "DELETE FROM #{t} WHERE hostname = ?", hostname
        end
        cnn.exec "DELETE FROM alert_group_targets WHERE kind = ? AND ref = ?", AlertTarget::KIND_HOST, hostname
        cnn.exec "DELETE FROM agents WHERE id = ?", id
      end
    end
  end
end
