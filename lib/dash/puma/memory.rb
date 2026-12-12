# frozen_string_literal: true

module Dash
  module Puma
    # A process's memory from /proc/<pid>/smaps_rollup. PSS splits each shared
    # page between the processes sharing it, so it is what a copy-on-write worker
    # really costs; RSS counts every shared page in full.
    class Memory
      FIELDS = { rss_bytes: "Rss", pss_bytes: "Pss" }.freeze

      def initialize(proc_root: "/proc")
        @proc_root = proc_root
      end

      # { rss_bytes:, pss_bytes: }, or {} where /proc (or the process) is missing.
      def call(pid)
        return {} unless pid

        rollup = File.read(File.join(@proc_root, pid.to_s, "smaps_rollup"))
        FIELDS.each_with_object({}) do |(key, field), found|
          kilobytes = rollup[/^#{field}:\s+(\d+) kB$/, 1]
          found[key] = Integer(kilobytes) * 1024 if kilobytes
        end
      rescue SystemCallError
        {}
      end
    end
  end
end
