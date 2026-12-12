# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Each case runs in its own Ruby, so the stand-in Rails never leaks into the other tests.
class RailtieTest < Minitest::Test
  FAKE_RAILS = <<~RUBY
    module Rails
      class Railtie
        def self.initializers = (@initializers ||= {})
        def self.initializer(name, &block) = Railtie.initializers[name] = block
      end
    end
    Middleware = Struct.new(:inserted) { def insert_before(index, klass) = inserted << [ index, klass ] }
    App = Struct.new(:config)
    Config = Struct.new(:middleware)
    def run_initializer
      middleware = Middleware.new([])
      Rails::Railtie.initializers.fetch("dash_puma.queue_time").call(App.new(Config.new(middleware)))
      middleware.inserted
    end
  RUBY

  def ruby(script)
    lib = File.expand_path("../lib", __dir__)
    out, status = Open3.capture2e(RbConfig.ruby, "-I", lib, "-e", script)
    assert status.success?, out
    out.strip
  end

  def test_inserts_queue_time_first_when_rails_is_loaded_before_the_gem
    out = ruby(FAKE_RAILS + <<~RUBY)
      require "dash/puma"
      p run_initializer
    RUBY

    assert_equal "[[0, Dash::Puma::QueueTime]]", out
  end

  def test_bundler_require_adds_the_railtie_after_the_puma_plugin_loaded_the_gem
    out = ruby(<<~RUBY + FAKE_RAILS + 'require "dash-puma"; p run_initializer')
      require "puma/plugin/dash"
    RUBY

    assert_equal "[[0, Dash::Puma::QueueTime]]", out
  end

  # A real Rails app, loaded the way a Rails app with `plugin :dash` loads it:
  # Puma's config requires the plugin first, then the app requires Rails, then Bundler.require.
  def test_a_real_rails_app_runs_queue_time_first
    out = ruby(<<~RUBY)
      require "puma/plugin/dash"
      require "rails"
      require "dash-puma"
      require "logger"
      class DashPumaTestApp < Rails::Application
        config.eager_load = false
        config.logger = Logger.new(nil)
        config.secret_key_base = "x" * 64
      end
      DashPumaTestApp.initialize!
      p DashPumaTestApp.middleware.first.klass
    RUBY

    assert_equal "Dash::Puma::QueueTime", out.lines.last.strip
  end

  def test_no_railtie_without_rails
    assert_equal "nil", ruby('require "dash-puma"; p defined?(Dash::Puma::Railtie)')
  end
end
