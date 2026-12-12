# frozen_string_literal: true

module Dash
  module Puma
    # Tells dash-proxy how long a request waited before the app started on it:
    # `Server-Timing: queue;dur=<ms>`, measured from the `X-Dash-Request-Start`
    # stamp dash-proxy puts on every hop (or a load balancer's `X-Request-Start`),
    # less the time Puma spent reading a slow client's body.
    class QueueTime
      REQUEST_START_HEADERS = %w[HTTP_X_DASH_REQUEST_START HTTP_X_REQUEST_START].freeze
      BODY_WAIT = "puma.request_body_wait"
      SERVER_TIMING = "server-timing"
      NUMBER = /\A\d+(?:\.\d+)?\z/

      class << self
        # The stamp as unix milliseconds: `t=<ms>`, `t=<s.us>` or a bare number, the
        # unit told apart by size (seconds, milliseconds or microseconds since 1970).
        # Rack joins a repeated header with ", "; the first stamp is the earliest hop.
        def parse(value)
          number = value.to_s.split(",").first.to_s.strip.delete_prefix("t=")
          return unless number.match?(NUMBER)

          stamp = Float(number)
          if stamp < 1e11 then stamp * 1000
          elsif stamp < 1e14 then stamp
          else stamp / 1000
          end
        end

        # Milliseconds the request queued, never below 0, or nil without a readable stamp.
        def queue_ms(env, now_ms)
          started = REQUEST_START_HEADERS.lazy.filter_map { |name| parse(env[name]) }.first
          return unless started

          [ now_ms - started - env[BODY_WAIT].to_f, 0 ].max.round(1)
        end

        def entry(queue)
          dur = queue == queue.to_i ? queue.to_i : queue
          "queue;dur=#{dur}"
        end
      end

      def initialize(app, clock: -> { Process.clock_gettime(Process::CLOCK_REALTIME, :float_millisecond) })
        @app = app
        @clock = clock
      end

      def call(env)
        queue = self.class.queue_ms(env, @clock.call)
        status, headers, body = @app.call(env)
        append(headers, self.class.entry(queue)) if queue
        [ status, headers, body ]
      end

      private
        # Rack 2 apps may still send `Server-Timing`, so the existing header is found
        # whatever its case, and a Rack 3 array value gets one more element.
        def append(headers, entry)
          name = headers.keys.find { |key| key.to_s.casecmp?(SERVER_TIMING) } || SERVER_TIMING
          headers[name] =
            case (existing = headers[name])
            when nil, "" then entry
            when Array then existing + [ entry ]
            else "#{existing}, #{entry}"
            end
        end
    end
  end
end
