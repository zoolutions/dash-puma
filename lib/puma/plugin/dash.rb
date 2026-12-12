# frozen_string_literal: true

# `plugin :dash` in config/puma.rb loads this file.
require "puma/plugin"
require_relative "../../dash/puma"

Puma::Plugin.create do
  def start(launcher)
    Dash::Puma::Reporter.attach(launcher, background: method(:in_background))
  end
end
