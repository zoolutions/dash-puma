# frozen_string_literal: true

require "test_helper"
require "net/http"
require "rbconfig"
require "socket"
require "timeout"

# A real Puma in cluster mode with `plugin :dash`: the file appears, follows TTIN,
# and a request through Dash::Puma::QueueTime carries the queue time.
class ClusterIntegrationTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("dash-puma-cluster")
    @stats = File.join(@dir, "run", "stats.json")
    @booted = File.join(@dir, "run", "booted")
    @port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    File.write(File.join(@dir, "config.ru"), <<~RUBY)
      require "dash/puma"
      use Dash::Puma::QueueTime
      run ->(_env) { [ 200, { "content-type" => "text/plain" }, [ "ok" ] ] }
    RUBY
    File.write(File.join(@dir, "puma.rb"), <<~RUBY)
      workers 2
      threads 1, 2
      bind "tcp://127.0.0.1:#{@port}"
      rackup "#{File.join(@dir, "config.ru")}"
      worker_check_interval 1
      plugin :dash
    RUBY
    @log = File.join(@dir, "puma.log")
    env = { "DASH_PUMA_STATS" => @stats, "DASH_PUMA_INTERVAL" => "0.1" }
    @pid = Process.spawn(env, RbConfig.ruby, Gem.bin_path("puma", "puma"), "-C", File.join(@dir, "puma.rb"),
                         out: @log, err: @log, chdir: @dir)
  end

  def teardown
    if @pid
      Process.kill("TERM", @pid)
      _, @status = Process.wait2(@pid)
    end
    FileUtils.rm_rf(@dir)
  end

  def test_the_stats_file_follows_puma
    stats = wait_for { |s| s["booted_workers"] == 2 }
    # Puma preloads by default once it runs more than one worker.
    assert_equal [ "cluster", @pid, 2, true ], stats.values_at("mode", "pid", "workers_target", "preload_app")
    assert_equal [ 0, 1 ], stats["workers"].map { |w| w["index"] }.sort

    Process.kill("TTIN", @pid)
    wait_for { |s| s["workers_target"] == 3 }
    stats = wait_for { |s| s["booted_workers"] == 3 }

    booted, target, at = File.read(@booted).split.map(&:to_i)
    assert_equal [ 3, 3 ], [ booted, target ]
    assert_in_delta Time.now.to_i, at, 5
    wait_for { |s| s["workers"].all? { |w| w["requests_count"] } }
    assert stats["workers"].all? { |w| w.key?("pss_bytes") } if File.exist?("/proc/self/smaps_rollup")
  end

  def test_a_response_carries_the_queue_time
    wait_for { |s| s["booted_workers"] == 2 }
    request = Net::HTTP::Get.new("/")
    request["X-Dash-Request-Start"] = "t=#{(Time.now.to_f * 1000).round - 50}"

    response = Net::HTTP.start("127.0.0.1", @port) { |http| http.request(request) }

    assert_equal "200", response.code
    assert_operator response["server-timing"][/\Aqueue;dur=([\d.]+)\z/, 1].to_f, :>=, 50
  end

  def test_puma_stops_cleanly_with_the_reporter_running
    wait_for { |s| s["booted_workers"] == 2 }

    Process.kill("TERM", @pid)
    status = Timeout.timeout(15) { Process.wait2(@pid).last }
    @pid = nil

    # Puma re-raises SIGTERM once it has stopped (raise_exception_on_sigterm), so TERM is a clean exit.
    assert status.success? || status.termsig == Signal.list.fetch("TERM"), File.read(@log)
    assert_match(/Goodbye/, File.read(@log))
    refute_match(/dash-puma\]|Error/, File.read(@log))
  end

  private
    def wait_for(timeout: 30)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        stats = File.exist?(@stats) && JSON.parse(File.read(@stats))
        return stats if stats && yield(stats)
        flunk "timed out; last stats: #{stats.inspect}\n#{File.read(@log)}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.05
      end
    end
end
