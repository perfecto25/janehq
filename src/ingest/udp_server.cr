require "socket"
require "log"
require "./processor"
require "../storage"

module JaneHQ
  # UDP msgpack listener for Jane agents (default port 25901). Same payload as
  # the TCP listener, but each datagram is one whole report (no EOF to wait for),
  # so a report larger than one datagram (~64 KB) cannot arrive intact.
  class UdpIngestServer
    Log = ::Log.for("ingest")

    MAX_DATAGRAM = 65_535

    def initialize(@storage : Storage | IngestWriter, @host : String = "0.0.0.0", @port : Int32 = 25901)
    end

    def listen
      server = UDPSocket.new
      server.bind(@host, @port)
      Log.info { "listening for agents (udp) on #{@host}:#{@port}" }
      buffer = Bytes.new(MAX_DATAGRAM)
      loop do
        size, addr = server.receive(buffer)
        # Copy out: the buffer is reused for the next datagram.
        handle(buffer[0, size].dup, addr)
      end
    end

    private def handle(bytes : Bytes, addr : Socket::Address)
      return if bytes.empty?

      Log.debug { "received #{bytes.size} bytes (udp) from #{addr}" }
      payload = Processor.process(bytes, @storage)
      Log.debug { "ingested report from #{payload.metrics.hostname}:\n#{payload.to_pretty_json}" }
      Log.info { "report (udp) from #{payload.metrics.hostname}: #{payload.checks.size} checks, #{payload.alert_count} alert(s)" }
    rescue ex
      Log.error(exception: ex) { "failed to process agent udp message" }
    end
  end
end
