# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Each case runs in its own Ruby, so the stand-in Rails never leaks into the other tests.
class RailtieTest < Minitest::Test
  QUEUE_TIME_OPERATIONS = "[[:insert_before, 0, Dash::Puma::QueueTime], [:move_before, 0, Dash::Puma::QueueTime]]"

  FAKE_RAILS = <<~RUBY
    module Rails
      class Railtie
        def self.initializers = (@initializers ||= {})
        def self.initializer(name, &block) = Railtie.initializers[name] = block
      end
    end
    Middleware = Struct.new(:operations) do
      def insert_before(index, klass) = operations << [ :insert_before, index, klass ]
      def move_before(index, klass) = operations << [ :move_before, index, klass ]
    end
    App = Struct.new(:config)
    Config = Struct.new(:app_middleware)
    def run_initializer
      middleware = Middleware.new([])
      Rails::Railtie.initializers.fetch("dash_puma.queue_time").call(App.new(Config.new(middleware)))
      middleware.operations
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

    assert_equal QUEUE_TIME_OPERATIONS, out
  end

  def test_bundler_require_adds_the_railtie_after_the_puma_plugin_loaded_the_gem
    out = ruby(<<~RUBY + FAKE_RAILS + 'require "dash-puma"; p run_initializer')
      require "puma/plugin/dash"
    RUBY

    assert_equal QUEUE_TIME_OPERATIONS, out
  end

  # A real Rails app, loaded the way a Rails app with `plugin :dash` loads it:
  # Puma's config requires the plugin first, then the app requires Rails, then Bundler.require.
  def rails_stack(configuration = "")
    out = ruby(<<~RUBY)
      require "puma/plugin/dash"
      require "rails"
      require "dash-puma"
      require "logger"
      class First
        def initialize(app) = @app = app
        def call(env) = @app.call(env)
      end
      class DashPumaTestApp < Rails::Application
        config.eager_load = false
        config.logger = Logger.new(nil)
        config.secret_key_base = "x" * 64
        #{configuration}
      end
      DashPumaTestApp.initialize!
      puts DashPumaTestApp.middleware.map(&:klass).join(" ")
    RUBY
    out.lines.last.split
  end

  def test_a_real_rails_app_runs_queue_time_first
    stack = rails_stack
    assert_equal "Dash::Puma::QueueTime", stack.first
    assert_equal 1, stack.count("Dash::Puma::QueueTime")
  end

  def test_queue_time_precedes_a_later_insert_at_zero
    stack = rails_stack(<<~RUBY)
      initializer("app.first") { |app| app.middleware.insert_before 0, First }
    RUBY

    assert_equal [ "Dash::Puma::QueueTime", "First" ], stack.first(2)
    assert_equal 1, stack.count("Dash::Puma::QueueTime")
  end

  def test_an_app_can_still_move_queue_time_first_itself
    stack = rails_stack("config.middleware.move_before 0, Dash::Puma::QueueTime")

    assert_equal "Dash::Puma::QueueTime", stack.first
    assert_equal 1, stack.count("Dash::Puma::QueueTime")
  end

  def test_an_app_can_still_delete_queue_time
    stack = rails_stack("config.middleware.delete Dash::Puma::QueueTime")

    refute_includes stack, "Dash::Puma::QueueTime"
  end

  def test_no_railtie_without_rails
    assert_equal "nil", ruby('require "dash-puma"; p defined?(Dash::Puma::Railtie)')
  end
end
