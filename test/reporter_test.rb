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
    first = JSON.parse(File.read(@settings.stats_path))["at"]
    wait_until { JSON.parse(File.read(@settings.stats_path))["at"] != first }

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

  # A temp file's name is random, so the same failure's message differs every tick.
  def test_a_failure_whose_message_changes_each_tick_is_logged_once
    calls = 0
    writer = Object.new
    writer.define_singleton_method(:write) do |**|
      calls += 1
      raise Errno::EROFS, "/tmp/dash-puma/.stats.json.1.#{SecureRandom.hex(6)}.tmp" if calls < 4
    end
    reporter(writer).start

    wait_until { calls >= 5 }

    assert_equal 1, @log.string.lines.grep(/EROFS/).size
  end

  # Ruby 3.2's NoMethodError message carries the receiver's inspect, address included.
  def test_a_failure_naming_a_fresh_object_each_tick_is_logged_once
    calls = 0
    writer = Object.new
    writer.define_singleton_method(:write) do |**|
      calls += 1
      raise NoMethodError, "undefined method `x' for #<Object:0x#{SecureRandom.hex(8)}>" if calls < 4
    end
    reporter(writer).start

    wait_until { calls >= 5 }

    assert_equal 1, @log.string.lines.grep(/NoMethodError/).size
  end

  # A different failure of the same class is news: the first one's line would hide it.
  def test_a_different_failure_of_the_same_class_is_logged_too
    calls = 0
    writer = Object.new
    writer.define_singleton_method(:write) do |**|
      calls += 1
      raise Errno::EACCES, "/run/stats" if calls < 3
      raise Errno::EACCES, "/run/booted" if calls < 5
    end
    reporter(writer).start

    wait_until { calls >= 6 }

    assert_equal [ 1, 1 ], [ %r{/run/stats}, %r{/run/booted} ].map { |path| @log.string.lines.grep(path).size }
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

  # stderr closed under the master (EPIPE) must not end the loop either.
  def test_a_log_that_cannot_be_written_does_not_end_the_loop
    calls = 0
    writer = Object.new
    writer.define_singleton_method(:write) do |**|
      calls += 1
      raise Errno::ENOSPC if calls < 3
    end
    log = Object.new
    log.define_singleton_method(:puts) { |*| raise Errno::EPIPE }
    @reporter = Dash::Puma::Reporter.new(writer, settings: @settings, log: log)
    @reporter.start

    wait_until { calls >= 4 }

    assert @reporter.alive?
  end

  def test_run_sweeps_leftover_temp_files_first
    stale = File.join(@dir, ".stats.json.#{Process.pid}.0123456789ab.tmp")
    File.write(stale, "{")

    reporter.start
    wait_until { File.exist?(@settings.booted_path) }

    refute File.exist?(stale)
  end

  def test_a_failed_sweep_is_logged_and_the_loop_runs
    writer = Dash::Puma::StatsWriter.new(FakeSources.cluster)
    writer.define_singleton_method(:sweep) { |**| [ "/tmp/x: Permission denied" ] }
    reporter(writer).start

    wait_until { File.exist?(@settings.booted_path) }

    assert_match(/cannot clean up .*Permission denied/, @log.string)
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
