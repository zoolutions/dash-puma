# frozen_string_literal: true

module Dash
  module Puma
    # Where the files go and how often, from the environment (README → Environment).
    Settings = Data.define(:stats_path, :booted_path, :interval) do
      self::DEFAULT_STATS_PATH = "/tmp/dash-puma/stats.json"
      self::DEFAULT_INTERVAL = 2.0
      self::MIN_INTERVAL = 0.1

      def self.from_env(env = ENV, log: $stderr)
        stats_path = present(env["DASH_PUMA_STATS"]) || self::DEFAULT_STATS_PATH
        new(stats_path: stats_path,
            booted_path: present(env["DASH_PUMA_BOOTED"]) || File.join(File.dirname(stats_path), "booted"),
            interval: interval(present(env["DASH_PUMA_INTERVAL"]), log))
      end

      def self.present(value) = value.to_s.strip.empty? ? nil : value.to_s.strip

      # A bad value must never stop Puma from booting: warn and keep the default.
      def self.interval(value, log)
        return self::DEFAULT_INTERVAL unless value

        seconds = Float(value, exception: false)
        return seconds if seconds&.finite? && seconds >= self::MIN_INTERVAL

        warn(log, "[dash-puma] DASH_PUMA_INTERVAL=#{value.inspect} is not a number of seconds of at least " \
                  "#{self::MIN_INTERVAL}; using #{self::DEFAULT_INTERVAL}")
        self::DEFAULT_INTERVAL
      end

      # Read while Puma boots: a closed stderr (EPIPE) must not stop it.
      def self.warn(log, line)
        log.puts line
      rescue IOError, SystemCallError
        nil
      end
    end
  end
end
