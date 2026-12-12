# frozen_string_literal: true

require "test_helper"
require "support/fake_sources"

class ReporterTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("dash-puma")
    @log = StringIO.new
    @settings = Dash::Puma::Settings.new(stats_path: File.join(@dir, "stats.json"),
                                         booted_path: File.join(@dir, "booted"), interval: 0.05)
  end

  def teardown
    @reporter&.stop
    @reporter&.join
    FileUtils.rm_rf(@dir)
  end

  def reporter(writer = Dash::Puma::StatsWriter.new(FakeSources.cluster))
    @reporter = Dash::Puma::Reporter.new(writer, settings: @settings, log: @log)
  end

  def test_writes_the_files_every_interval_until_stopped
    reporter.start
    wait_until { File.exist?(@settings.booted_path) }
    first = File.stat(@settings.stats_path).ino
    wait_until { File.stat(@settings.stats_path).ino != first }

    @reporter.stop
    @reporter.join

    refute @reporter.alive?
  end

  def test_start_runs_one_thread
    reporter
    assert_same @reporter.start, @reporter.start
  end

  def test_the_thread_is_named
    reporter.start

    assert_equal "dash-puma stats", @reporter.start.name
  end

  def test_a_failing_tick_is_logged_once_and_the_loop_goes_on
    calls = 0
    writer = Object.new
    writer.define_singleton_method(:write) do |**|
      calls += 1
      raise Errno::EROFS, "/tmp/dash-puma" if calls < 4
    end
    reporter(writer).start

    wait_until { calls >= 5 }

    assert_equal 1, @log.string.lines.grep(/EROFS/).size
    assert_equal 1, @log.string.lines.grep(/recovered/).size
  end

  def test_an_exception_outside_standard_error_still_does_not_kill_the_loop
    calls = 0
    writer = Object.new
    writer.define_singleton_method(:write) do |**|
      calls += 1
      raise NotImplementedError, "no fork here" if calls == 1
    end
    reporter(writer).start

    wait_until { calls >= 2 }

    assert_match(/NotImplementedError/, @log.string)
  end

  def test_stop_from_a_signal_trap
    reporter.start
    previous = Signal.trap("USR2") { @reporter.stop }
    Process.kill("USR2", Process.pid)

    @reporter.join(2)

    refute @reporter.alive?
  ensure
    Signal.trap("USR2", previous || "DEFAULT")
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
