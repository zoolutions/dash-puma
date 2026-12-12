# frozen_string_literal: true

require "test_helper"
require "support/fake_sources"
require "dash/puma/cli"
require "open3"
require "rbconfig"

class CLITest < Minitest::Test
  NOW = Time.utc(2026, 12, 12, 10, 0, 2)

  def setup
    @dir = Dir.mktmpdir("dash-puma")
    @stats = File.join(@dir, "stats.json")
    writer = Dash::Puma::StatsWriter.new(FakeSources.cluster, memory: ->(_pid, **) { { rss_bytes: 512_000_000, pss_bytes: 301_000_000 } },
                                                              clock: -> { NOW })
    writer.write(stats_path: @stats, booted_path: File.join(@dir, "booted"))
    @out = StringIO.new
    @err = StringIO.new
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def run_cli(*argv, env: { "DASH_PUMA_STATS" => @stats })
    Dash::Puma::CLI.new(out: @out, err: @err, env: env, clock: -> { NOW + 1.5 }).run(argv)
  end

  def test_stats_json_pretty_prints_the_file
    assert_equal 0, run_cli("stats", "--json")
    assert_equal JSON.pretty_generate(JSON.parse(File.read(@stats))) + "\n", @out.string
  end

  def test_stats_summarises_for_humans
    assert_equal 0, run_cli("stats")

    assert_equal <<~TEXT, @out.string
      puma 8.2.0 cluster, pid 1, phase 0: 2 of 3 workers booted (written 1.5s ago)
      threads 3:3, worker_shutdown_timeout 30s, force_shutdown_after forever, preload_app yes

      worker  pid  booted  busy/max  backlog  requests  pss      rss
      0       12   yes     2/3       0        1042      287 MiB  488 MiB
      1       13   yes     2/3       0        1042      287 MiB  488 MiB
      2       14   no      -/-       -        -         287 MiB  488 MiB
    TEXT
  end

  def test_memory_too_large_for_a_float_still_summarises
    huge = 10**400
    File.write(@stats, File.read(@stats).sub(/"pss_bytes":\d+/, %("pss_bytes":#{huge})))

    assert_equal 0, run_cli("stats")
    assert_includes @out.string, "#{(huge / 1_048_576r).round} MiB"
  end

  def test_a_newer_schema_is_named_not_misread
    File.write(@stats, JSON.generate(JSON.parse(File.read(@stats)).merge("schema" => 2)))

    assert_equal 1, run_cli("stats")
    assert_match(/stats\.json has schema 2; this dash-puma reads schema 1/, @err.string)
  end

  # --json only re-prints the file, whatever its schema and shape.
  def test_json_prints_a_file_of_another_schema_as_it_is
    File.write(@stats, JSON.generate({ "schema" => 2, "pools" => [] }))

    assert_equal 0, run_cli("stats", "--json")
    assert_equal({ "schema" => 2, "pools" => [] }, JSON.parse(@out.string))
  end

  # JSON reads 1e400 as Infinity, which JSON cannot write back.
  def test_json_of_a_field_that_overflows_a_float_is_an_error_not_a_trace
    File.write(@stats, File.read(@stats).sub(/"backlog":\d+/, '"backlog":1e400'))

    assert_equal 1, run_cli("stats", "--json")
    assert_match(/cannot read .*stats\.json: /, @err.string)
  end

  def test_path_flag_overrides_the_environment
    assert_equal 0, run_cli("stats", "--json", "--path", @stats, env: {})
    assert_equal 1, JSON.parse(@out.string)["schema"]
  end

  def test_a_missing_file_says_where_it_looked
    assert_equal 1, run_cli("stats", env: { "DASH_PUMA_STATS" => File.join(@dir, "nope.json") })
    assert_match(/no stats file at .*nope\.json: is Puma running with `plugin :dash`\?/, @err.string)
  end

  def test_a_file_that_is_not_json_is_an_error_not_a_trace
    File.write(@stats, "{half")

    assert_equal 1, run_cli("stats")
    assert_match(/cannot read .*stats\.json: /, @err.string)
  end

  def test_an_unreadable_path_is_an_error_not_a_trace
    assert_equal 1, run_cli("stats", "--path", @dir)
    assert_match(/cannot read /, @err.string)
  end

  def test_json_that_is_not_a_stats_file_is_an_error_not_a_trace
    [ "null", "[]", "{}" ].each do |content|
      File.write(@stats, content)
      @err = StringIO.new

      assert_equal 1, run_cli("stats"), content
      assert_match(/is not a dash-puma stats file/, @err.string)
    end
  end

  def test_a_stats_object_with_wrong_types_is_an_error_not_a_trace
    good = JSON.parse(File.read(@stats))
    worker = good["workers"].first
    [ { schema: 1, at: "x" }, { schema: 1, at: "2026-12-12T10:00:00Z" },
      { schema: 1, at: "2026-12-12T10:00:00Z", threads: {}, shutdown: {}, workers: [] },
      good.merge("shutdown" => nil), good.merge("threads" => nil), good.merge("workers" => [ 1 ]), good.merge("workers" => {}),
      good.merge("mode" => 1), good.merge("booted_workers" => "2"),
      good.merge("workers" => [ worker.merge("pss_bytes" => "x") ]),
      good.merge("workers" => [ worker.merge("rss_bytes" => "x") ]),
      JSON.generate(good).sub(/"pss_bytes":\d+/, '"pss_bytes":1e400') ].each do |content|
      File.write(@stats, content.is_a?(String) ? content : JSON.generate(content))
      @err = StringIO.new

      assert_equal 1, run_cli("stats"), content.inspect
      assert_match(/is not a dash-puma stats file/, @err.string)
      @err = StringIO.new
      assert_equal 1, run_cli("stats", "--json"), "--json #{content.inspect}"
      assert_match(/is not a dash-puma stats file/, @err.string)
    end
  end

  def test_usage
    assert_equal 0, run_cli("--help")
    assert_match(/Usage: dash-puma stats \[--json\] \[--path PATH\]/, @out.string)
  end

  def test_an_unknown_command_is_a_usage_error
    assert_equal 64, run_cli("frobnicate")
    assert_match(/Usage:/, @err.string)
  end

  def test_the_executable
    exe = File.expand_path("../exe/dash-puma", __dir__)
    out, status = Open3.capture2e({ "DASH_PUMA_STATS" => @stats }, RbConfig.ruby, "-I", File.expand_path("../lib", __dir__),
                                  exe, "stats", "--json")

    assert status.success?, out
    assert_equal "cluster", JSON.parse(out)["mode"]
  end
end
