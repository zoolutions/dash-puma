# frozen_string_literal: true

require "test_helper"
require "puma"
require "puma/configuration"
require "puma/launcher"
require "puma/log_writer"
require "puma/server"
require "net/http"

# Dash::Puma::Source against the real Puma in the bundle (CI runs Puma 7 and 8).
class SourceTest < Minitest::Test
  def launcher(**settings)
    config = ::Puma::Configuration.new do |c|
      c.app { |_env| [ 200, {}, [ "ok" ] ] }
      c.bind "tcp://127.0.0.1:0"
      settings.each { |key, value| c.public_send(key, *Array(value)) }
    end
    ::Puma::Launcher.new(config, log_writer: ::Puma::LogWriter.null)
  end

  def runner(launcher) = launcher.instance_variable_get(:@runner)

  # A worker's check-in, as Puma's workers send it: Puma 7.0 expects both max keys every time.
  def ping(handle, **status)
    status = { backlog_max: 0, reactor_max: 0 }.merge(status)
    handle.ping!(status.map { |k, v| %("#{k}":#{v}) }.join(", ").then { "{#{_1}}" })
  end

  def test_cluster_mode
    l = launcher(workers: 2, threads: [ 1, 3 ], worker_shutdown_timeout: 12, preload_app!: [])
    source = Dash::Puma::Source.new(l)
    handle = ::Puma::Cluster::WorkerHandle.new(0, 4242, 0, l.options)
    handle.boot!
    ping(handle, backlog: 1, running: 3, pool_capacity: 2, busy_threads: 1, max_threads: 3, requests_count: 7)
    runner(l).workers << handle << ::Puma::Cluster::WorkerHandle.new(1, nil, 0, l.options)

    assert_equal [ "cluster", 2, 0, { min: 1, max: 3 }, 12, nil, true ],
                 [ source.mode, source.workers_target, source.phase, source.threads,
                   source.worker_shutdown_timeout, source.force_shutdown_after, source.preload_app ]
    assert_equal ::Puma::Const::PUMA_VERSION, source.puma_version
    assert_equal({ index: 0, pid: 4242, phase: 0, booted: true, shutting_down: false, last_checkin: handle.last_checkin,
                   backlog: 1, running: 3, pool_capacity: 2, busy_threads: 1, max_threads: 3, requests_count: 7 },
                 source.workers.first)
    assert_equal [ 1, false, nil ], source.workers.last.values_at(:index, :booted, :busy_threads)
  end

  def test_cluster_mode_follows_ttin
    l = launcher(workers: 2)
    source = Dash::Puma::Source.new(l)

    l.options[:workers] += 1

    assert_equal 3, source.workers_target
  end

  def test_force_shutdown_after_is_reported_in_seconds
    assert_equal 0, Dash::Puma::Source.new(launcher(force_shutdown_after: :immediately)).force_shutdown_after
    assert_equal 25, Dash::Puma::Source.new(launcher(force_shutdown_after: 25)).force_shutdown_after
  end

  # Cluster#stats calls WorkerHandle#reset_max, so the next ping would drop a
  # backlog_max that every other reader (an APM's Puma plugin) has not seen yet.
  def test_reading_a_cluster_keeps_puma_backlog_max
    l = launcher(workers: 1)
    handle = ::Puma::Cluster::WorkerHandle.new(0, 4242, 0, l.options)
    runner(l).workers << handle
    ping(handle, backlog: 0, backlog_max: 5)

    Dash::Puma::StatsWriter.new(Dash::Puma::Source.new(l)).payload
    ping(handle, backlog: 0, backlog_max: 0)

    assert_equal 5, handle.last_status[:backlog_max]
  end

  def test_single_mode_before_the_server_runs
    source = Dash::Puma::Source.new(launcher)

    assert_equal [ "single", 1, false ], [ source.mode, source.workers_target, source.preload_app ]
    assert_equal [ { index: 0, pid: Process.pid, phase: 0, booted: false, shutting_down: false, last_checkin: nil, backlog: nil, running: nil,
                     pool_capacity: nil, busy_threads: nil, max_threads: nil, requests_count: nil } ],
                 source.workers
  end

  # Server#stats resets the thread pool's backlog_max and the reactor's reactor_max:
  # drive a real backlog, read it the way the writer does, then ask Puma.
  def test_reading_a_single_server_keeps_puma_backlog_max
    l = launcher(threads: [ 1, 1 ])
    release = Queue.new
    server = ::Puma::Server.new(->(_env) { release.pop; [ 200, {}, [ "ok" ] ] }, nil,
                                { min_threads: 1, max_threads: 1, log_writer: ::Puma::LogWriter.null })
    port = server.add_tcp_listener("127.0.0.1", 0).addr[1]
    server.run
    runner(l).instance_variable_set(:@server, server)
    clients = 3.times.map { Thread.new { Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/")) } }
    wait_until { server.backlog.to_i >= 1 }

    payload = Dash::Puma::StatsWriter.new(Dash::Puma::Source.new(l)).payload
    3.times { release << true }
    clients.each(&:join)

    worker = payload[:workers].first
    assert_equal [ true, 1, 1 ], worker.values_at(:booted, :running, :max_threads)
    assert_operator worker[:backlog], :>=, 1
    assert_operator server.stats[:backlog_max], :>=, 1
  ensure
    3.times { release << true } if release
    server&.stop(true)
  end

  def test_a_worker_sent_term_is_shutting_down
    l = launcher(workers: 2)
    handle = ::Puma::Cluster::WorkerHandle.new(0, nil, 0, l.options)
    handle.boot!
    runner(l).workers << handle
    handle.term!

    assert_equal [ true, true ], Dash::Puma::Source.new(l).workers.first.values_at(:booted, :shutting_down)
  end

  def test_single_mode_is_never_shutting_down
    refute Dash::Puma::Source.new(launcher).workers.first[:shutting_down]
  end

  # A Puma that moved the runner must fail loudly (the tick logs it), never
  # report a healthy-looking empty single-mode file.
  def test_an_unknown_runner_raises
    l = launcher
    l.instance_variable_set(:@runner, nil)

    error = assert_raises(Dash::Puma::Source::UnsupportedPuma) { Dash::Puma::Source.new(l).workers }
    assert_match(/#{Regexp.escape(::Puma::Const::PUMA_VERSION)}/, error.message)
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
