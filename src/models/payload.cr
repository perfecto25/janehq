require "json"

module JaneHQ
  # Wire model for what a Jane agent pushes each cycle. Mirrors the agent's
  # structs (jane/src/monitor.cr Check, jane/src/info.cr Metrics). The agent
  # encodes `results.to_json` and then msgpack-encodes that JSON *string*, so
  # on the server we msgpack-decode to a String and then `Payload.from_json`.
  class Payload
    include JSON::Serializable

    getter checks : Array(Check)
    getter metrics : Metrics
    getter unmonitored : Array(String) = [] of String
    # Full agent config (TOML-as-JSON). Captured but unused in phase 1.
    getter config : JSON::Any?

    def alert_count : Int32
      @checks.count(&.alert?)
    end
  end

  class Check
    include JSON::Serializable

    getter name : String
    getter status : String # "ok" or "alert"
    getter current : String
    getter threshold : String
    getter message : String
    getter tags : Array(String) = [] of String
    getter description : String?

    def alert? : Bool
      @status == "alert"
    end
  end

  # One process in the agent's top-N lists. Rates are per second; the agent
  # omits the I/O fields when it can't read them (e.g. Xorg).
  struct ProcDetails
    include JSON::Serializable

    getter cmdline : String? = nil
    getter uptime_seconds : Int64? = nil
    getter user : String? = nil
  end

  struct ProcInfo
    include JSON::Serializable

    getter pid : Int64
    getter name : String
    getter details : ProcDetails? = nil
    getter cpu_pct : Float64 = 0.0
    getter rss_bytes : Int64 = 0_i64
    getter io_read_bps : Float64? = nil
    getter io_write_bps : Float64? = nil

    def io_bps : Float64
      (io_read_bps || 0.0) + (io_write_bps || 0.0)
    end
  end

  struct TopProcs
    include JSON::Serializable

    getter by_memory : Array(ProcInfo) = [] of ProcInfo
    getter by_cpu : Array(ProcInfo) = [] of ProcInfo
    getter by_disk_io : Array(ProcInfo) = [] of ProcInfo
  end

  # Raw kernel counters for one network interface (jane/src/utils/network.cr
  # Network::Stats::Iface). They only ever grow; Storage derives rates from the
  # difference between two reports.
  struct NetIface
    include JSON::Serializable

    getter name : String
    getter operstate : String = "unknown"
    getter mtu : Int32 = 0
    getter speed_mbps : Int32? = nil
    getter rx_bytes : Int64 = 0
    getter tx_bytes : Int64 = 0
    getter rx_packets : Int64 = 0
    getter tx_packets : Int64 = 0
    getter rx_multicast : Int64 = 0
    getter rx_errors : Int64 = 0
    getter tx_errors : Int64 = 0
    getter rx_dropped : Int64 = 0
    getter tx_dropped : Int64 = 0

    def initialize(@name, @operstate = "unknown", @mtu = 0, @speed_mbps = nil, @rx_bytes = 0_i64, @tx_bytes = 0_i64,
                   @rx_packets = 0_i64, @tx_packets = 0_i64, @rx_multicast = 0_i64, @rx_errors = 0_i64,
                   @tx_errors = 0_i64, @rx_dropped = 0_i64, @tx_dropped = 0_i64)
    end

    # Counters in the fixed column order used by the net_* tables.
    def counters : StaticArray(Int64, 9)
      StaticArray[rx_bytes, tx_bytes, rx_packets, tx_packets, rx_multicast, rx_errors, tx_errors, rx_dropped, tx_dropped]
    end
  end

  # Kernel counters and gauges from the agent's `metrics.system` (jane/src/utils/sysstats.cr).
  # Names are `<group>.<field>` (`tcp.retrans_segs`, `disk.sda.read_bytes`, `temp.coretemp.Core 0`).
  # Counters only grow; Storage turns the difference between two reports into rates.
  struct SystemStats
    include JSON::Serializable

    getter counters : Hash(String, Int64) = {} of String => Int64
    getter gauges : Hash(String, Float64) = {} of String => Float64

    def initialize(@counters = {} of String => Int64, @gauges = {} of String => Float64)
    end
  end

  struct Metrics
    include JSON::Serializable

    getter hostname : String
    getter os : String
    getter kernel : String
    getter uptime : String
    getter cpu_model : String
    getter cpu_cores : Int32
    getter cpu_usage : String
    getter load_avg : String
    getter total_memory : String
    getter used_memory : String
    getter free_memory : String
    getter memory_usage : String
    getter jane_version : String
    # Newer agents only; nil from older ones.
    getter top_procs : TopProcs? = nil
    # Newer agents only; nil from older ones.
    getter interfaces : Array(NetIface)? = nil
    # Newer agents only; nil from older ones.
    getter system : SystemStats? = nil
  end
end
