# frozen_string_literal: true

require_relative "lib/dash/puma/version"

Gem::Specification.new do |spec|
  spec.name = "dash-puma"
  spec.version = Dash::Puma::VERSION
  spec.authors = [ "Mikael Henriksson" ]
  spec.email = [ "mikael@mhenrixon.com" ]

  spec.summary = "Puma reports to dash: a stats file and a queue-time header"
  spec.description = "A Puma plugin that keeps a JSON stats file current inside the container, " \
                     "and a Rack middleware that sends Server-Timing: queue;dur=<ms>. " \
                     "No listener, no token, no network path."
  spec.homepage = "https://github.com/zoolutions/dash-puma"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"

  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir["lib/**/*.rb", "exe/*", "README.md", "CHANGELOG.md", "LICENSE"]
  spec.bindir = "exe"
  spec.executables = [ "dash-puma" ]
  spec.require_paths = [ "lib" ]

  spec.add_dependency "puma", ">= 7.0", "< 11"
  spec.add_dependency "rack", ">= 2.2", "< 4"
end
