# frozen_string_literal: true

require "test_helper"

class MemoryTest < Minitest::Test
  def setup
    @proc_root = Dir.mktmpdir("proc")
    FileUtils.mkdir_p(File.join(@proc_root, "12"))
    @rollup = File.join(@proc_root, "12", "smaps_rollup")
    FileUtils.cp(File.expand_path("fixtures/smaps_rollup", __dir__), @rollup)
    @now = 100.0
  end

  def teardown
    FileUtils.rm_rf(@proc_root)
  end

  def memory(ttl: 15) = Dash::Puma::Memory.new(proc_root: @proc_root, ttl: ttl, clock: -> { @now })

  def test_reads_rss_and_pss_in_bytes
    assert_equal({ rss_bytes: 512_000_000, pss_bytes: 300_999_680 }, memory.call(12))
  end

  def test_nothing_where_proc_is_missing
    assert_equal({}, memory.call(99))
    assert_equal({}, memory.call(nil))
  end

  # Reading smaps_rollup walks the whole address space (about 30 ms for a 1.5 GB
  # process), so a pid is read at most once per ttl.
  def test_a_pid_is_read_at_most_once_per_ttl
    m = memory
    m.call(12)
    File.write(@rollup, "Rss: 1 kB\nPss: 1 kB\n")

    @now += 14
    assert_equal 512_000_000, m.call(12)[:rss_bytes]

    @now += 2
    assert_equal({ rss_bytes: 1024, pss_bytes: 1024 }, m.call(12))
  end

  def test_a_ttl_of_zero_reads_every_time
    m = memory(ttl: 0)
    m.call(12)
    File.write(@rollup, "Rss: 1 kB\nPss: 1 kB\n")

    assert_equal 1024, m.call(12)[:rss_bytes]
  end

  def test_cache_false_reads_fresh_and_keeps_nothing
    m = memory
    m.call(12, cache: false)
    File.write(@rollup, "Rss: 1 kB\nPss: 1 kB\n")

    assert_equal 1024, m.call(12, cache: false)[:rss_bytes]
    assert_empty m.cached_pids
  end

  # Old workers' pids must not pile up in the cache across restarts.
  def test_pids_not_asked_for_lately_are_forgotten
    m = memory
    m.call(12)

    @now += 40
    m.call(99)

    assert_equal [ 99 ], m.cached_pids
  end
end
