# frozen_string_literal: true

module Dash
  module Puma
    # The one place that reaches into Puma's internals. A Puma release that moves
    # them changes this file and nothing else.
    #
    # It never calls `Puma.stats`, `Launcher#stats` or `Server#stats`: each resets
    # Puma's max counters (WorkerHandle#reset_max, Server#reset_max), so a poll
    # every few seconds would zero backlog_max and reactor_max for every other
    # reader, such as an APM's Puma plugin. It reads the same numbers through
    # readers that change nothing.
    class Source
      STATUS_KEYS = %i[backlog running pool_capacity busy_threads max_threads requests_count].freeze

      # The runner is not one this adapter knows: a Puma release moved its internals.
      class UnsupportedPuma < StandardError; end

      def initialize(launcher)
        @launcher = launcher
      end

      def puma_version = ::Puma::Const::PUMA_VERSION

      def pid = Process.pid

      def mode = cluster? ? "cluster" : "single"

      # Puma's own `workers` option, which TTIN and TTOU move. Single mode runs one server.
      def workers_target = cluster? ? options[:workers] : 1

      def phase = cluster? ? runner.instance_variable_get(:@phase).to_i : 0

      def threads = { min: options[:min_threads], max: options[:max_threads] }

      def worker_shutdown_timeout = options[:worker_shutdown_timeout]

      # Seconds Puma gives in-flight requests on shutdown; nil when it waits forever (-1).
      def force_shutdown_after
        seconds = options[:force_shutdown_after]
        seconds unless seconds.nil? || seconds.negative?
      end

      def preload_app = cluster? && options[:preload_app] ? true : false

      def workers = cluster? ? cluster_workers : [ single_worker ]

      private
        def options = @launcher.options

        # Raises rather than guess: a moved runner must show up as a logged failure,
        # never as a healthy-looking single-mode file with nothing booted.
        def runner
          runner = @launcher.instance_variable_get(:@runner)
          return runner if (defined?(::Puma::Cluster) && runner.is_a?(::Puma::Cluster)) ||
                           (defined?(::Puma::Single) && runner.is_a?(::Puma::Single))

          raise UnsupportedPuma, "dash-puma cannot read Puma #{::Puma::Const::PUMA_VERSION}'s runner (#{runner.class})"
        end

        def cluster? = defined?(::Puma::Cluster) && runner.is_a?(::Puma::Cluster)

        # WorkerHandle#last_status is the worker's last check-in, replaced (never
        # mutated) on each ping, so reading it from this thread is safe. dup: the
        # master's loop adds and removes handles while we iterate.
        def cluster_workers
          runner.workers.dup.map do |handle|
            status = handle.last_status
            { index: handle.index, pid: handle.pid, phase: handle.phase, booted: handle.booted?,
              shutting_down: handle.term?, last_checkin: handle.last_checkin,
              **STATUS_KEYS.to_h { |key| [ key, status[key] ] } }
          end
        end

        def single_worker
          server = runner.instance_variable_get(:@server)
          running = server&.running
          status = running.nil? ? {} : single_status(server)
          { index: 0, pid: Process.pid, phase: 0, booted: !running.nil?, shutting_down: false,
            last_checkin: running.nil? ? nil : Time.now, **STATUS_KEYS.to_h { |key| [ key, status[key] ] } }
        end

        def single_status(server)
          pool = server.instance_variable_get(:@thread_pool)
          { backlog: server.backlog, running: server.running, pool_capacity: server.pool_capacity,
            busy_threads: pool&.busy_threads, max_threads: server.max_threads, requests_count: server.requests_count }
        end
    end
  end
end
