# frozen_string_literal: true

require "test_helper"
require "puma"
require "puma/configuration"
require "puma/launcher"
require "puma/log_writer"
require "puma/plugin/dash"

class PluginTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("dash-puma")
    @env = { "DASH_PUMA_STATS" => File.join(@dir, "stats.json"), "DASH_PUMA_INTERVAL" => "0.05" }
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def launcher
    config = ::Puma::Configuration.new do |c|
      c.app { |_env| [ 200, {}, [ "ok" ] ] }
      c.bind "tcp://127.0.0.1:0"
    end
    ::Puma::Launcher.new(config, log_writer: ::Puma::LogWriter.null)
  end

  def test_registers_as_dash
    assert ::Puma::Plugins.find("dash")
  end

  def test_start_queues_one_background_block
    background = ::Puma::Plugins.instance_variable_get(:@background)
    before = background.size

    ::Puma::Plugins.find("dash").new.start(launcher)

    assert_equal before + 1, background.size
  ensure
    background.pop while background && background.size > before
  end

  # Puma runs a plugin's background block in the master, after the app is loaded
  # and before any worker forks, so a worker never carries the thread.
  def test_attach_writes_from_the_background_block_until_puma_stops
    l = launcher
    blocks = []
    Dash::Puma::Reporter.attach(l, background: ->(&block) { blocks << block }, env: @env, log: StringIO.new)
    thread = Thread.new { blocks.fetch(0).call }

    wait_until { File.exist?(File.join(@dir, "booted")) }
    l.events.fire_after_stopped!

    assert thread.join(2), "the reporter did not stop with Puma"
    assert_equal "0 1", File.read(File.join(@dir, "booted")).split.first(2).join(" ")
    assert_equal "single", JSON.parse(File.read(File.join(@dir, "stats.json")))["mode"]
  ensure
    thread&.kill
  end

  # Puma fires before_restart for a phased restart or a refork too, in a master
  # that keeps running: the reporter must not stop. A hot restart execs, which
  # ends the thread on its own.
  def test_attach_keeps_writing_through_before_restart
    l = launcher
    blocks = []
    Dash::Puma::Reporter.attach(l, background: ->(&block) { blocks << block }, env: @env, log: StringIO.new)
    thread = Thread.new { blocks.fetch(0).call }
    wait_until { File.exist?(File.join(@dir, "booted")) }

    l.events.fire_before_restart!
    first = JSON.parse(File.read(File.join(@dir, "stats.json")))["at"]
    wait_until { JSON.parse(File.read(File.join(@dir, "stats.json")))["at"] != first }

    assert thread.alive?
  ensure
    l&.events&.fire_after_stopped!
    thread&.join(2)
  end

  private
    def wait_until(timeout: 5)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      until yield
        flunk "timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.01
      end
    end
end
