# frozen_string_literal: true

module Dash
  module Puma
    # Rewrites the stats files every `interval` seconds in Puma's master. A tick
    # that fails is logged to stderr and the loop goes on: reporting must never
    # take the master down.
    class Reporter
      THREAD_NAME = "dash-puma stats"
      TEMP_PART = /\.\d+\.\h{12}\.tmp\b/ # StatsWriter's ".<pid>.<hex>.tmp"
      ADDRESS = /0x\h+/ # an object's inspect, as in Ruby 3.2's NoMethodError

      # Wires a reporter into a booting Puma: the loop runs in the plugin's
      # background block, which Puma starts in the master only, and it stops on
      # Puma's after_stopped event. Not on before_restart: Puma fires that for a
      # phased restart and a refork too, in a master that keeps running. A hot
      # restart execs, which ends the thread with the old process image.
      def self.attach(launcher, background:, env: ENV, log: $stderr)
        reporter = new(StatsWriter.new(Source.new(launcher)), settings: Settings.from_env(env, log: log), log: log)
        background.call { reporter.run }
        launcher.events.after_stopped { reporter.stop }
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
        sweep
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
        def sweep
          return unless @writer.respond_to?(:sweep)

          @writer.sweep(stats_path: @settings.stats_path, booted_path: @settings.booted_path)
                 .each { |failure| log "[dash-puma] cannot clean up #{failure}" }
        rescue StandardError => e
          log "[dash-puma] cannot clean up #{File.dirname(@settings.stats_path)}: #{e.class}: #{e.message}"
        end

        def tick
          @writer.write(stats_path: @settings.stats_path, booted_path: @settings.booted_path)
          recovered if @failure
        rescue StandardError, ScriptError => e # ScriptError: a NotImplementedError must not end the loop either
          failed(e)
        end

        # One line per new failure, not one every tick. A message may name a temp
        # file, whose pid and random part change every tick, or an object address:
        # those are left out of the comparison.
        def failed(error)
          message = "#{error.class}: #{error.message}"
          failure = message.gsub(TEMP_PART, ".tmp").gsub(ADDRESS, "0x")
          log "[dash-puma] cannot write #{@settings.stats_path}: #{message}" unless failure == @failure
          @failure = failure
        end

        def recovered
          log "[dash-puma] stats file writes recovered"
          @failure = nil
        end

        # A closed stderr (EPIPE) must not end the loop either.
        def log(line)
          @log.puts line
        rescue IOError, SystemCallError
          nil
        end
    end
  end
end
