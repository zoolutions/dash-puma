# frozen_string_literal: true

require_relative "test_helper"
require "yaml"

# Pins the Takt setup (takt.yml, .devcontainer/). Gemfile.lock is not
# committed, so nothing installed the gems before a job and the first run on a
# fresh machine had none; prepare installs them into a volume that outlives
# the job.
class TaktTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  ROOT_CD = 'root=$(git rev-parse --show-toplevel) && cd "$root"'

  def read(path) = File.read(File.join(ROOT, path))
  def takt = YAML.safe_load(read("takt.yml"))
  def dockerfile = read(".devcontainer/Dockerfile")

  def test_jobs_run_in_the_devcontainer
    assert_equal ".devcontainer", takt.fetch("image")
  end

  def test_prepare_installs_the_gems_before_every_job
    assert_equal "bundle install --quiet", takt.fetch("prepare")
  end

  def test_gems_live_in_a_volume_and_the_image_reads_utf8
    assert_match %r{^VOLUME \["/usr/local/bundle"\]$}, dockerfile
    assert_match(/^ENV LANG=C\.UTF-8$/, dockerfile)
  end

  # cd "$(git rev-parse …)" is cd "" when git fails, which succeeds and stays
  # put; the job would then run in the wrong directory.
  def test_the_root_cd_fails_outside_a_git_checkout
    Dir.mktmpdir do |dir|
      # Nothing from the caller may point git back at a checkout.
      env = { "GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_CEILING_DIRECTORIES" => File.dirname(dir) }

      refute system(env, "sh", "-c", "#{ROOT_CD} && true", chdir: dir, err: File::NULL)
    end
  end

  def test_names_the_test_and_lint_jobs_each_stopping_at_ten_minutes
    jobs = takt.fetch("jobs")

    assert_equal %w[lint test], jobs.keys.sort
    # A job starts in the caller's subdirectory; rubocop there lints only it.
    assert_equal %(#{ROOT_CD} && bundle exec rake test), jobs.dig("test", "run")
    assert_equal %(#{ROOT_CD} && bundle exec rubocop --parallel), jobs.dig("lint", "run")
    assert_equal [ "10m" ], jobs.values.map { |job| job.fetch("timeout") }.uniq
  end
end
