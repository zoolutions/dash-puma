# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require "time"

module Dash
  module Puma
    # Turns a Source into the schema-1 payload dash reads (README → The stats file),
    # and writes it, plus the one-line `booted` file, so no reader sees half a file.
    class StatsWriter
      SCHEMA = 1

      def initialize(source, memory: Memory.new, clock: -> { Time.now })
        @source = source
        @memory = memory
        @clock = clock
      end

      def payload
        workers = @source.workers.map { |worker| worker_entry(worker) }
        { schema: SCHEMA, at: iso8601(@clock.call), server: "puma", puma: @source.puma_version, pid: @source.pid,
          mode: @source.mode, workers_target: @source.workers_target,
          booted_workers: workers.count { |worker| worker[:booted] && !worker[:shutting_down] }, phase: @source.phase,
          threads: @source.threads,
          shutdown: { worker_shutdown_timeout: @source.worker_shutdown_timeout,
                      force_shutdown_after: @source.force_shutdown_after },
          preload_app: @source.preload_app,
          workers: workers }
      end

      # `<booted_workers> <workers_target> <unix_seconds>`: a shell reads it with
      # `read` and judges its age against the host's own `date +%s`.
      def booted_line(payload)
        "#{payload[:booted_workers]} #{payload[:workers_target]} #{Time.iso8601(payload[:at]).to_i}\n"
      end

      def write(stats_path:, booted_path:)
        current = payload
        replace(stats_path, JSON.generate(current) + "\n")
        replace(booted_path, booted_line(current))
        current
      end

      # Removes the temp files an earlier process left: a hot restart that execs
      # mid-write leaves one behind under this same pid. Another pid's temp file is
      # removed only once it is older than STALE_TEMP seconds, since a master
      # sharing the directory may be mid-write. Returns what it could not remove.
      STALE_TEMP = 60

      def sweep(stats_path:, booted_path:)
        [ stats_path, booted_path ].flat_map do |path|
          Dir.glob(File.join(File.dirname(path), ".#{File.basename(path)}.*.tmp")).filter_map do |temp|
            File.unlink(temp) if left_behind?(temp)
            nil
          rescue Errno::ENOENT
            nil # another master renamed it away meanwhile
          rescue SystemCallError => e
            "#{temp}: #{e.message}"
          end
        end
      end

      private
        def worker_entry(worker)
          worker.merge(last_checkin: worker[:last_checkin] && iso8601(worker[:last_checkin]))
                .merge(@memory.call(worker[:pid], cache: worker[:booted] ? true : false))
        end

        def iso8601(time) = time.getutc.iso8601(3) # getutc: Time#utc converts Puma's own Time in place

        def left_behind?(temp)
          return false unless File.file?(temp) && !File.symlink?(temp) && File.owned?(temp)

          File.basename(temp).split(".")[-3] == Process.pid.to_s || File.mtime(temp) < Time.now - STALE_TEMP
        end

        # A temp file in the same directory, renamed over the old one: rename is
        # atomic within a filesystem, so a reader gets the old file or the new one.
        # The temp name is random and created exclusively, so a symlink planted in a
        # world-writable /tmp is never followed.
        def replace(path, content)
          dir = File.dirname(path)
          FileUtils.mkdir_p(dir)
          temp = File.join(dir, ".#{File.basename(path)}.#{Process.pid}.#{SecureRandom.hex(6)}.tmp")
          created = false
          File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o644) do |file|
            created = true
            file.chmod(0o644)
            file.write(content)
          end
          File.rename(temp, path)
        rescue StandardError
          File.unlink(temp) if created && File.exist?(temp) # only a file this call created
          raise
        end
    end
  end
end
