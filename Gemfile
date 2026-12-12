# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# CI pins the Puma line under test (`PUMA_VERSION="~> 7.0"`); locally the newest Puma resolves.
gem "puma", ENV["PUMA_VERSION"] if ENV["PUMA_VERSION"]

group :development do
  gem "minitest", "~> 5.25"
  gem "rake", "~> 13.0"
  gem "railties" # test/railtie_test.rb boots a real Rails app
end

group :rubocop do
  gem "rubocop-rails-omakase", require: false
end
