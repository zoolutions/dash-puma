# frozen_string_literal: true

# Bundler.require loads this file. Puma's config (`plugin :dash`) has usually
# loaded dash/puma before Rails, so the Railtie is decided here, once Rails is in.
require_relative "dash/puma"
require_relative "dash/puma/railtie" if defined?(::Rails::Railtie)
