# frozen_string_literal: true

require "test_helper"
require "net/http"
require "rbconfig"
require "socket"
require "timeout"
require "puma"
require "puma/dsl"

# A real Puma in cluster mode with `plugin :dash`: the file appears, follows TTIN,
# TTOU and every kind of restart, and a request through Dash::Puma::QueueTime
# carries the queue time.
class ClusterIntegrationTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("dash-puma-cluster")
    @stats = File.join(@dir, "run", "stats.json")
    @booted = File.join(@dir, "run", "booted")
    @log = File.join(@dir, "puma.log")
    @port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    File.write(File.join(@dir, "config.ru"), <<~RUBY)
      require "dash/puma"
      use Dash::Puma::QueueTime
      run ->(_env) { [ 200, { "content-type" => "text/plain" }, [ "ok" ] ] }
    RUBY
  end

  def teardown
    if @pid
      Process.kill("TERM", @pid)
      Timeout.timeout(15) { Process.wait2(@pid) }
    end
  rescue Errno::ESRCH, Errno::ECHILD
    nil # Puma already exited and was reaped
  ensure
    FileUtils.rm_rf(@dir)
  end

  def boot(extra = "")
    File.write(File.join(@dir, "puma.rb"), <<~RUBY)
      workers 2
      threads 1, 2
      bind "tcp://127.0.0.1:#{@port}"
      rackup "#{File.join(@dir, "config.ru")}"
      worker_check_interval 1
      plugin :dash
      #{extra}
    RUBY
    # A hot restart execs Puma from its own directory with Bundler's ORIGINAL_ENV, which
    # Bundler rebuilds from the BUNDLER_ORIG_* that `bundle exec` left: drop those, so
    # the exec keeps this bundle.
    env = { "DASH_PUMA_STATS" => @stats, "DASH_PUMA_INTERVAL" => "0.1",
            "BUNDLE_GEMFILE" => File.expand_path("../../Gemfile", __dir__), "RUBYOPT" => "-rbundler/setup" }
    ENV.each_key { |name| env[name] = nil if name.start_with?("BUNDLER_ORIG_") }
    @pid = Process.spawn(env, RbConfig.ruby, Gem.bin_path("puma", "puma"), "-C", File.join(@dir, "puma.rb"),
                         out: @log, err: @log, chdir: @dir)
  end

  def test_the_stats_file_follows_ttin
    boot
    stats = wait_for { |s| s["booted_workers"] == 2 }
    # Puma preloads by default once it runs more than one worker.
    assert_equal [ "cluster", @pid, 2, true ], stats.values_at("mode", "pid", "workers_target", "preload_app")
    assert_equal [ 0, 1 ], stats["workers"].map { |w| w["index"] }.sort

    Process.kill("TTIN", @pid)
    wait_for { |s| s["workers_target"] == 3 }
    stats = wait_for { |s| s["booted_workers"] == 3 }

    # Each file is replaced atomically, but the booted file a moment after
    # stats.json: a reader can catch the new stats and the previous booted line.
    booted, target, at = wait_for_booted { |line| line.first(2) == [ 3, 3 ] }
    assert_equal [ 3, 3 ], [ booted, target ]
    assert_in_delta Time.now.to_i, at, 5
    wait_for { |s| s["workers"].all? { |w| w["requests_count"] } }
    assert stats["workers"].all? { |w| w.key?("pss_bytes") } if File.exist?("/proc/self/smaps_rollup")
  end

  def test_the_stats_file_follows_ttou
    boot
    wait_for { |s| s["booted_workers"] == 2 }

    Process.kill("TTOU", @pid)

    stats = wait_for { |s| s["workers_target"] == 1 && s["booted_workers"] == 1 }
    assert_operator stats["workers"].count { |w| w["booted"] && !w["shutting_down"] }, :==, 1
  end

  # A phased restart fires Puma's before_restart in a master that keeps running:
  # the reporter must keep writing through it.
  def test_the_stats_file_follows_a_phased_restart
    boot("preload_app! false")
    wait_for { |s| s["booted_workers"] == 2 }

    Process.kill("USR1", @pid)

    stats = wait_for { |s| s["phase"] == 1 && s["workers"].map { |w| w["phase"] } == [ 1, 1 ] && s["booted_workers"] == 2 }
    assert_equal @pid, stats["pid"]
    assert_fresh stats
  end

  def test_the_stats_file_follows_a_fork_worker_refork
    boot("preload_app! false\nfork_worker")
    wait_for { |s| s["booted_workers"] == 2 }

    Process.kill("URG", @pid)

    stats = wait_for { |s| s["phase"] == 1 && s["workers"].map { |w| w["phase"] } == [ 1, 1 ] && s["booted_workers"] == 2 }
    assert_fresh stats
  end

  # Puma 8.1+: a mold worker is promoted and the workers fork from it.
  def test_the_stats_file_follows_a_mold_worker_refork
    skip "mold_worker needs Puma 8.1+" unless ::Puma::DSL.method_defined?(:mold_worker)

    boot("preload_app! false\nmold_worker")
    wait_for { |s| s["booted_workers"] == 2 }

    Process.kill("URG", @pid)

    stats = wait_for { |s| s["phase"] >= 1 && s["workers"].all? { |w| w["phase"] >= 1 } && s["booted_workers"] == 2 }
    assert_fresh stats
  end

  # A hot restart execs the master: the thread ends with the old image and the
  # plugin starts a new one.
  def test_the_stats_file_survives_a_hot_restart
    boot
    before = wait_for { |s| s["booted_workers"] == 2 }

    Process.kill("USR2", @pid)

    stats = wait_for { |s| s["booted_workers"] == 2 && s["workers"].map { |w| w["pid"] }.sort != before["workers"].map { |w| w["pid"] }.sort }
    assert_equal @pid, stats["pid"]
    assert_fresh stats
  end

  def test_a_response_carries_the_queue_time
    boot
    wait_for { |s| s["booted_workers"] == 2 }
    request = Net::HTTP::Get.new("/")
    request["X-Dash-Request-Start"] = "t=#{(Time.now.to_f * 1000).round - 50}"

    response = Net::HTTP.start("127.0.0.1", @port) { |http| http.request(request) }

    assert_equal "200", response.code
    assert_operator response["server-timing"][/\Aqueue;dur=([\d.]+)\z/, 1].to_f, :>=, 50
  end

  def test_puma_stops_cleanly_with_the_reporter_running
    boot
    wait_for { |s| s["booted_workers"] == 2 }

    Process.kill("TERM", @pid)
    status = Timeout.timeout(15) { Process.wait2(@pid).last }
    @pid = nil

    # Puma re-raises SIGTERM once it has stopped (raise_exception_on_sigterm), so TERM is a clean exit.
    assert status.success? || status.termsig == Signal.list.fetch("TERM"), log
    assert_match(/Goodbye/, log)
    refute_match(/dash-puma\]|Error/, log)
  end

  private
    # The Puma log has UTF-8 marks in it; the test's locale may be US-ASCII.
    def log = File.read(@log, encoding: "UTF-8")

    def assert_fresh(stats)
      assert_in_delta Time.now.to_f, Time.iso8601(stats["at"]).to_f, 2
    end

    def wait_for(timeout: 30)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        stats = read_stats
        return stats if stats && yield(stats)
        flunk "timed out; last stats: #{stats.inspect}\n#{log}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.05
      end
    end

    def wait_for_booted(timeout: 30)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        line = File.read(@booted).split.map(&:to_i)
        return line if yield(line)
        flunk "timed out; last booted line: #{line.inspect}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.05
      end
    end

    def read_stats
      File.exist?(@stats) && JSON.parse(File.read(@stats))
    rescue Errno::ENOENT
      nil
    end
end
