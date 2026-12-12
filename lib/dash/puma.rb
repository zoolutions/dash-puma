# frozen_string_literal: true

require_relative "puma/version"

module Dash
  # Inside this namespace a bare `Puma` is Dash::Puma: the server is always `::Puma`.
  module Puma
  end
end

require_relative "puma/queue_time"
require_relative "puma/memory"
require_relative "puma/source"
require_relative "puma/stats_writer"
require_relative "puma/settings"
require_relative "puma/reporter"
require_relative "puma/railtie" if defined?(::Rails::Railtie)
