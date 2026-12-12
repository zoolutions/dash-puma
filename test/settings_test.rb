# frozen_string_literal: true

require "test_helper"

class SettingsTest < Minitest::Test
  def settings(env, log: StringIO.new) = Dash::Puma::Settings.from_env(env, log: log)

  def test_defaults
    assert_equal [ "/tmp/dash-puma/stats.json", "/tmp/dash-puma/booted", 2.0 ],
                 settings({}).to_h.values_at(:stats_path, :booted_path, :interval)
  end

  def test_the_booted_file_sits_next_to_the_stats_file
    assert_equal "/var/run/app/booted", settings({ "DASH_PUMA_STATS" => "/var/run/app/puma.json" }).booted_path
  end

  def test_every_path_and_the_interval_come_from_the_environment
    env = { "DASH_PUMA_STATS" => "/a/stats.json", "DASH_PUMA_BOOTED" => "/b/up", "DASH_PUMA_INTERVAL" => "0.5" }

    assert_equal [ "/a/stats.json", "/b/up", 0.5 ], settings(env).to_h.values_at(:stats_path, :booted_path, :interval)
  end

  def test_blank_values_fall_back_to_the_defaults
    assert_equal "/tmp/dash-puma/stats.json", settings({ "DASH_PUMA_STATS" => "", "DASH_PUMA_INTERVAL" => "" }).stats_path
  end

  def test_an_infinite_interval_keeps_the_default
    assert_equal 2.0, settings({ "DASH_PUMA_INTERVAL" => "1e400" }).interval
  end

  def test_an_unusable_interval_warns_and_keeps_the_default
    log = StringIO.new

    [ "soon", "0", "-1" ].each { |value| assert_equal 2.0, settings({ "DASH_PUMA_INTERVAL" => value }, log: log).interval }
    assert_equal 3, log.string.lines.grep(/DASH_PUMA_INTERVAL/).size
  end
end
