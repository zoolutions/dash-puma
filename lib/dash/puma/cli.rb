# frozen_string_literal: true

require "json"
require "optparse"
require "time"

module Dash
  module Puma
    # `dash-puma stats [--json] [--path PATH]`: the stats file, for a human at a
    # shell inside the container. dash itself reads the file with `cat`.
    class CLI
      USAGE = "Usage: dash-puma stats [--json] [--path PATH]"
      EX_USAGE = 64
      COLUMNS = %w[worker pid booted busy/max backlog requests pss rss].freeze

      def initialize(out: $stdout, err: $stderr, env: ENV, clock: -> { Time.now })
        @out = out
        @err = err
        @env = env
        @clock = clock
      end

      def run(argv)
        options = parse(argv.dup)
        return options if options.is_a?(Integer)

        stats(**options)
      end

      private
        def parse(argv)
          options = { json: false, path: nil }
          parser = OptionParser.new(USAGE) do |opts|
            opts.on("--json", "Print the file as indented JSON") { options[:json] = true }
            opts.on("--path PATH", "The stats file (default: $DASH_PUMA_STATS, else #{Settings::DEFAULT_STATS_PATH})") { |path| options[:path] = path }
            opts.on("-h", "--help") { @out.puts opts.help; return 0 }
          end
          command, *rest = parser.parse(argv)
          return options if command == "stats" && rest.empty?

          usage_error(parser)
        rescue OptionParser::ParseError => e
          @err.puts e.message
          usage_error(parser)
        end

        def usage_error(parser)
          @err.puts parser.help
          EX_USAGE
        end

        def stats(json:, path:)
          path ||= Settings.from_env(@env, log: @err).stats_path
          payload = JSON.parse(File.read(path))
          if other_schema?(payload)
            return other_schema(path, payload["schema"]) unless json # --json only re-prints the file
          elsif !stats_file?(payload)
            return not_stats(path)
          end

          @out.puts json ? JSON.pretty_generate(payload) : summary(payload)
          0
        rescue Errno::ENOENT
          @err.puts "no stats file at #{path}: is Puma running with `plugin :dash`?"
          1
        rescue SystemCallError, JSON::ParserError, JSON::GeneratorError => e # GeneratorError: 1e400 reads as Infinity
          @err.puts "cannot read #{path}: #{e.message}"
          1
        end

        # A newer (or older) writer: its shape is not this reader's to judge.
        def other_schema?(payload)
          payload.is_a?(Hash) && payload["schema"].is_a?(Integer) && payload["schema"] != StatsWriter::SCHEMA
        end

        # The shape summary reads, checked up front so a bug in summary still traces.
        def stats_file?(payload)
          payload.is_a?(Hash) && payload["schema"].is_a?(Integer) && timestamp?(payload["at"]) &&
            %w[puma mode].all? { |key| payload[key].is_a?(String) } &&
            %w[pid workers_target booted_workers phase].all? { |key| payload[key].is_a?(Integer) } &&
            payload["threads"].is_a?(Hash) && payload["shutdown"].is_a?(Hash) &&
            payload["workers"].is_a?(Array) && payload["workers"].all? { |worker| worker?(worker) }
        end

        # Memory is divided for display: a whole number of bytes, as the writer emits, or absent.
        def worker?(worker)
          worker.is_a?(Hash) && %w[pss_bytes rss_bytes].all? { |key| worker[key].nil? || worker[key].is_a?(Integer) }
        end

        def timestamp?(value)
          value.is_a?(String) && Time.iso8601(value)
        rescue ArgumentError
          false
        end

        def other_schema(path, schema)
          @err.puts "#{path} has schema #{schema}; this dash-puma reads schema #{StatsWriter::SCHEMA}"
          1
        end

        def not_stats(path)
          @err.puts "#{path} is not a dash-puma stats file"
          1
        end

        def summary(stats)
          age = (@clock.call - Time.iso8601(stats["at"])).round(1)
          threads = stats["threads"]
          shutdown = stats["shutdown"]
          [ "puma #{stats["puma"]} #{stats["mode"]}, pid #{stats["pid"]}, phase #{stats["phase"]}: " \
            "#{stats["booted_workers"]} of #{stats["workers_target"]} workers booted (written #{age}s ago)",
            "threads #{threads["min"]}:#{threads["max"]}, worker_shutdown_timeout #{shutdown["worker_shutdown_timeout"]}s, " \
            "force_shutdown_after #{shutdown["force_shutdown_after"]&.then { "#{_1}s" } || "forever"}, " \
            "preload_app #{stats["preload_app"] ? "yes" : "no"}",
            "",
            table(stats["workers"]) ].join("\n")
        end

        def table(workers)
          rows = [ COLUMNS ] + workers.map { |worker| row(worker) }
          widths = COLUMNS.each_index.map { |i| rows.map { |r| r[i].length }.max }
          rows.map { |r| r.each_with_index.map { |cell, i| cell.ljust(widths[i]) }.join("  ").rstrip }.join("\n")
        end

        def row(worker)
          [ worker["index"].to_s, worker["pid"].to_s, worker["booted"] ? "yes" : "no",
            "#{worker["busy_threads"] || "-"}/#{worker["max_threads"] || "-"}",
            (worker["backlog"] || "-").to_s, (worker["requests_count"] || "-").to_s,
            mebibytes(worker["pss_bytes"]), mebibytes(worker["rss_bytes"]) ]
        end

        def mebibytes(bytes) = bytes ? "#{(bytes / 1_048_576r).round} MiB" : "-"
    end
  end
end
