# frozen_string_literal: true

module Dash
  module Puma
    # Rewrites the stats files every `interval` seconds in Puma's master. A tick
    # that fails is logged to stderr and the loop goes on: reporting must never
    # take the master down.
    class Reporter
      THREAD_NAME = "dash-puma stats"

      # Wires a reporter into a booting Puma: the loop runs in the plugin's
      # background block, which Puma starts in the master only, and it stops on
      # Puma's after_stopped and before_restart events.
      def self.attach(launcher, background:, env: ENV, log: $stderr)
        reporter = new(StatsWriter.new(Source.new(launcher)), settings: Settings.from_env(env, log: log), log: log)
        background.call { reporter.run }
        launcher.events.after_stopped { reporter.stop }
        launcher.events.before_restart { reporter.stop }
        reporter
      end

      def initialize(writer, settings:, log: $stderr)
        @writer = writer
        @settings = settings
        @log = log
        @stop = Thread::Queue.new
        @failure = nil
      end

      # The loop on a thread of its own, for use outside the Puma plugin.
      def start
        @thread ||= Thread.new { run }.tap { |thread| thread.name = THREAD_NAME }
      end

      def run
        Thread.current.name = THREAD_NAME
        loop do
          tick
          break if @stop.pop(timeout: @settings.interval)
        end
      end

      # Safe from a signal trap (Puma fires after_stopped inside its SIGTERM trap):
      # a Queue push takes no Mutex.
      def stop
        @stop << :stop
      end

      def join(limit = nil) = @thread&.join(limit)

      def alive? = @thread&.alive? || false

      private
        def tick
          @writer.write(stats_path: @settings.stats_path, booted_path: @settings.booted_path)
          recovered if @failure
        rescue StandardError, ScriptError => e # ScriptError: a NotImplementedError must not end the loop either
          failed(e)
        end

        # One line per new failure, not one every tick.
        def failed(error)
          message = "#{error.class}: #{error.message}"
          @log.puts "[dash-puma] cannot write #{@settings.stats_path}: #{message}" unless message == @failure
          @failure = message
        end

        def recovered
          @log.puts "[dash-puma] stats file writes recovered"
          @failure = nil
        end
    end
  end
end
