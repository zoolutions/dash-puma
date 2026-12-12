# frozen_string_literal: true

module Dash
  module Puma
    # A process's memory from /proc/<pid>/smaps_rollup. PSS splits each shared
    # page between the processes sharing it, so it is what a copy-on-write worker
    # really costs; RSS counts every shared page in full.
    #
    # The kernel walks the whole address space for each read (about 30 ms for a
    # 1.5 GB process), so a pid is read at most once per `ttl` seconds and the
    # stats file reuses the last reading in between.
    class Memory
      FIELDS = { rss_bytes: "Rss", pss_bytes: "Pss" }.freeze

      def initialize(proc_root: "/proc", ttl: 15, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @proc_root = proc_root
        @ttl = ttl
        @clock = clock
        @cache = {}
      end

      # { rss_bytes:, pss_bytes: }, or {} where /proc (or the process) is missing.
      # `cache: false` reads fresh and keeps nothing: a booting worker's memory
      # changes as it loads the app.
      def call(pid, cache: true)
        return {} unless pid

        now = @clock.call
        forget_older_than(now - (2 * @ttl))
        return read(pid).tap { @cache.delete(pid) } unless cache

        read_at, reading = @cache[pid]
        return reading if read_at && now - read_at < @ttl

        read(pid).tap { |fresh| @cache[pid] = [ now, fresh ] }
      end

      def cached_pids = @cache.keys

      private
        def read(pid)
          rollup = File.read(File.join(@proc_root, pid.to_s, "smaps_rollup"))
          FIELDS.each_with_object({}) do |(key, field), found|
            kilobytes = rollup[/^#{field}:\s+(\d+) kB$/, 1]
            found[key] = Integer(kilobytes) * 1024 if kilobytes
          end
        rescue SystemCallError
          {}
        end

        def forget_older_than(cutoff)
          @cache.delete_if { |_pid, (read_at, _reading)| read_at < cutoff }
        end
    end
  end
end
