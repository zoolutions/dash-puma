# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "dash/puma"
require "minitest/autorun"
require "minitest/mock"
require "fileutils"
require "tmpdir"
require "json"
