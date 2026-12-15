require "log"
require "../storage"

module JaneHQ
  # Single ingest writer. TCP/UDP handlers hand decoded reports to `persist`,
  # which queues them; one fiber drains the queue and commits whatever has piled
  # up (up to MAX_BATCH) in one SQLite transaction. SQLite has one writer at a
  # time anyway, so funnelling writes through one place costs nothing and turns
  # N commits into one under load. The queue is bounded: when the writer falls
  # behind, handlers block (TCP agents just wait; UDP datagrams queue in the
  # kernel) instead of memory growing without limit.
  class IngestWriter
    Log = ::Log.for("ingest")

    MAX_BATCH  =  100
    QUEUE_SIZE = 2048

    def initialize(@storage : Storage)
      @queue = Channel({Payload, Int64}).new(QUEUE_SIZE)
      @done = Channel(Nil).new
      spawn run
    end

    # Queue a report. `now` is taken at receipt, not at commit time.
    def persist(payload : Payload, now : Int64 = Time.utc.to_unix)
      @queue.send({payload, now})
    end

    # Stop accepting reports and wait for the queue to drain (shutdown, specs).
    def close
      @queue.close
      @done.receive
    end

    private def run
      while first = @queue.receive?
        batch = [first]
        while batch.size < MAX_BATCH
          select
          when item = @queue.receive?
            break unless item
            batch << item
          else
            break
          end
        end
        flush(batch)
      end
      @done.send(nil)
    end

    private def flush(batch : Array({Payload, Int64}))
      @storage.persist_batch(batch) do |payload, ex|
        Log.error(exception: ex) { "failed to store report from #{payload.metrics.hostname}" }
      end
      Log.debug { "stored batch of #{batch.size} report(s)" }
    rescue ex
      Log.error(exception: ex) { "ingest batch failed" }
    end
  end
end
