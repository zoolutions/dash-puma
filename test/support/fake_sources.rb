# frozen_string_literal: true

# Stand-ins for Dash::Puma::Source: the writer only reads these methods.
module FakeSources
  CHECKIN = Time.utc(2026, 12, 12, 10, 0, 0)

  Base = Struct.new(:mode, :workers_target, :phase, :preload_app, :workers, keyword_init: true) do
    def puma_version = "8.2.0"
    def pid = 1
    def threads = { min: 3, max: 3 }
    def worker_shutdown_timeout = 30
    def force_shutdown_after = nil
  end

  def self.worker(index, pid, booted: true, **status)
    { index: index, pid: pid, phase: 0, booted: booted, shutting_down: false, last_checkin: CHECKIN,
      backlog: 0, running: 3, pool_capacity: 1, busy_threads: 2, max_threads: 3, requests_count: 1042 }.merge(status)
  end

  def self.cluster
    Base.new(mode: "cluster", workers_target: 3, phase: 0, preload_app: true,
             workers: [ worker(0, 12), worker(1, 13), worker(2, 14, booted: false, running: nil, pool_capacity: nil,
                                                          busy_threads: nil, max_threads: nil, requests_count: nil,
                                                          backlog: nil) ])
  end

  def self.single
    Base.new(mode: "single", workers_target: 1, phase: 0, preload_app: false, workers: [ worker(0, 1) ])
  end
end
