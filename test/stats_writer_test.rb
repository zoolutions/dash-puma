# frozen_string_literal: true

require "test_helper"
require "support/fake_sources"

class StatsWriterTest < Minitest::Test
  NOW = Time.utc(2026, 12, 12, 10, 0, 2, 250_000)

  def setup
    @proc_root = Dir.mktmpdir("proc")
    FileUtils.mkdir_p(File.join(@proc_root, "12"))
    FileUtils.cp(File.expand_path("fixtures/smaps_rollup", __dir__), File.join(@proc_root, "12", "smaps_rollup"))
    @dir = Dir.mktmpdir("dash-puma")
  end

  def teardown
    FileUtils.rm_rf([ @proc_root, @dir ])
  end

  def writer(source)
    Dash::Puma::StatsWriter.new(source, memory: Dash::Puma::Memory.new(proc_root: @proc_root), clock: -> { NOW })
  end

  def test_cluster_payload_is_schema_1
    payload = writer(FakeSources.cluster).payload

    assert_equal(
      { schema: 1, at: "2026-12-12T10:00:02.250Z", server: "puma", puma: "8.2.0", pid: 1,
        mode: "cluster", workers_target: 3, booted_workers: 2, phase: 0,
        threads: { min: 3, max: 3 },
        shutdown: { worker_shutdown_timeout: 30, force_shutdown_after: nil },
        preload_app: true },
      payload.except(:workers)
    )
    assert_equal(
      { index: 0, pid: 12, phase: 0, booted: true, shutting_down: false, last_checkin: "2026-12-12T10:00:00.000Z",
        backlog: 0, running: 3, pool_capacity: 1, busy_threads: 2, max_threads: 3, requests_count: 1042,
        rss_bytes: 512_000_000, pss_bytes: 300_999_680 },
      payload[:workers].first
    )
  end

  # last_checkin is Puma's own WorkerHandle Time: Time#utc would convert it in place.
  def test_a_check_in_time_is_read_not_changed
    source = FakeSources.cluster
    checkin = Time.new(2026, 12, 12, 11, 0, 0, "+01:00")
    source.workers[0] = source.workers[0].merge(last_checkin: checkin)

    assert_equal "2026-12-12T10:00:00.000Z", writer(source).payload[:workers].first[:last_checkin]
    refute checkin.utc?
  end

  def test_memory_is_left_out_where_proc_has_nothing
    worker = writer(FakeSources.cluster).payload[:workers][1]

    refute worker.key?(:rss_bytes)
    refute worker.key?(:pss_bytes)
  end

  def test_a_worker_that_has_not_checked_in_reports_nulls
    worker = writer(FakeSources.cluster).payload[:workers][2]

    assert_equal [ false, nil, nil ], worker.values_at(:booted, :busy_threads, :requests_count)
  end

  def test_single_mode_reports_one_worker
    payload = writer(FakeSources.single).payload

    assert_equal [ "single", 1, 1, false ], payload.values_at(:mode, :workers_target, :booted_workers, :preload_app)
    assert_equal 1, payload[:workers].size
  end

  # A worker Puma has sent TERM still reads booted until it is reaped: it is not counted.
  def test_a_worker_shutting_down_is_not_counted_as_booted
    source = FakeSources.cluster
    source.workers[0] = source.workers[0].merge(shutting_down: true)

    assert_equal 1, writer(source).payload[:booted_workers]
  end

  def test_booted_line
    assert_equal "2 3 1797069602\n", writer(FakeSources.cluster).booted_line(writer(FakeSources.cluster).payload)
  end

  def test_write_puts_both_files_in_place
    stats = File.join(@dir, "nested", "stats.json")
    booted = File.join(@dir, "nested", "booted")

    writer(FakeSources.cluster).write(stats_path: stats, booted_path: booted)

    assert_equal 1, JSON.parse(File.read(stats))["schema"]
    assert_equal 2, JSON.parse(File.read(stats))["booted_workers"]
    assert_equal "2 3 1797069602\n", File.read(booted)
    assert_equal %w[booted stats.json], Dir.children(File.join(@dir, "nested")).sort
  end

  # A rename replaces the directory entry, so the inode changes; a write in place
  # (which a reader could catch half-done) would keep it.
  def test_write_renames_a_new_file_over_the_old_one
    stats = File.join(@dir, "stats.json")
    booted = File.join(@dir, "booted")
    writer(FakeSources.cluster).write(stats_path: stats, booted_path: booted)
    before = [ File.stat(stats).ino, File.stat(booted).ino ]
    keep = [ File.open(stats), File.open(booted) ] # hold the old inodes so they cannot be reused

    writer(FakeSources.cluster).write(stats_path: stats, booted_path: booted)

    refute_equal before[0], File.stat(stats).ino
    refute_equal before[1], File.stat(booted).ino
  ensure
    keep&.each(&:close)
  end

  # /tmp is world-writable: a symlink planted where a temp file goes is never followed.
  def test_a_planted_symlink_is_never_written_through
    target = File.join(@dir, "victim")
    File.write(target, "keep")
    File.symlink(target, File.join(@dir, ".stats.json.#{Process.pid}.0123456789ab.tmp"))

    SecureRandom.stub(:hex, "0123456789ab") do
      assert_raises(Errno::EEXIST) do
        writer(FakeSources.cluster).write(stats_path: File.join(@dir, "stats.json"), booted_path: File.join(@dir, "booted"))
      end
    end

    assert_equal "keep", File.read(target)
    assert File.symlink?(File.join(@dir, ".stats.json.#{Process.pid}.0123456789ab.tmp")), "the planted link is not ours to remove"
  end

  # A hot restart execs mid-write at most once per USR2: the next run sweeps what it left.
  # This pid's own temp files are left by the image a hot restart replaced; another
  # pid's are stale only once they are old (a master sharing the directory may be mid-write).
  def test_sweep_removes_temp_files_a_previous_process_left
    stats = File.join(@dir, "stats.json")
    booted = File.join(@dir, "booted")
    own = File.join(@dir, ".stats.json.#{Process.pid}.0123456789ab.tmp")
    old = File.join(@dir, ".booted.4242.0123456789ab.tmp")
    fresh = File.join(@dir, ".stats.json.4243.0123456789ab.tmp")
    [ own, old, fresh ].each { |path| File.write(path, "{") }
    File.utime(Time.now - 120, Time.now - 120, old)
    File.write(File.join(@dir, "unrelated.tmp"), "keep")

    assert_empty writer(FakeSources.cluster).sweep(stats_path: stats, booted_path: booted)

    assert_equal [ ".stats.json.4243.0123456789ab.tmp", "unrelated.tmp" ], Dir.children(@dir).sort
  end

  # Another master sharing the directory renamed its temp file away between the
  # glob and the unlink: nothing to report.
  def test_sweep_ignores_a_temp_file_that_vanished
    own = File.join(@dir, ".stats.json.#{Process.pid}.0123456789ab.tmp")
    File.write(own, "{")
    vanish = ->(path) { File.delete(path) if File.exist?(path); raise Errno::ENOENT, path }

    failures = File.stub(:unlink, vanish) do
      writer(FakeSources.cluster).sweep(stats_path: File.join(@dir, "stats.json"), booted_path: File.join(@dir, "b"))
    end

    assert_empty failures
  end

  # A file it cannot remove is reported, and the sweep goes on with the rest.
  def test_sweep_reports_what_it_could_not_remove
    stats = File.join(@dir, "stats.json")
    first = File.join(@dir, ".stats.json.#{Process.pid}.000000000001.tmp")
    second = File.join(@dir, ".stats.json.#{Process.pid}.000000000002.tmp")
    [ first, second ].each { |path| File.write(path, "{") }
    unlink = File.method(:unlink)
    failing = ->(path) { path == first ? raise(Errno::EACCES, path) : unlink.call(path) }

    failures = File.stub(:unlink, failing) { writer(FakeSources.cluster).sweep(stats_path: stats, booted_path: File.join(@dir, "b")) }

    assert_equal 1, failures.size
    assert_match(/EACCES|Permission denied/, failures.first)
    refute File.exist?(second)
  end

  def test_sweep_without_a_directory_is_fine
    writer(FakeSources.cluster).sweep(stats_path: File.join(@dir, "none", "s.json"), booted_path: File.join(@dir, "none", "b"))
  end

  # Without preload_app a worker loads the app after it forks: a booting worker's
  # memory is read fresh every tick, and only a booted worker's reading is reused.
  def test_memory_is_cached_only_for_booted_workers
    asked = []
    memory = ->(pid, cache:) { asked << [ pid, cache ]; {} }

    Dash::Puma::StatsWriter.new(FakeSources.cluster, memory: memory, clock: -> { NOW }).payload

    assert_equal [ [ 12, true ], [ 13, true ], [ 14, false ] ], asked
  end

  def test_files_are_world_readable
    stats = File.join(@dir, "stats.json")
    booted = File.join(@dir, "booted")

    writer(FakeSources.cluster).write(stats_path: stats, booted_path: booted)

    assert_equal 0o644, File.stat(stats).mode & 0o777
    assert_equal 0o644, File.stat(booted).mode & 0o777
  end

  def test_a_failed_write_leaves_no_temp_file
    stats = File.join(@dir, "stats.json")
    File.stub(:rename, ->(*) { raise Errno::EACCES }) do
      assert_raises(Errno::EACCES) { writer(FakeSources.cluster).write(stats_path: stats, booted_path: File.join(@dir, "b")) }
    end

    assert_empty Dir.children(@dir)
  end
end
