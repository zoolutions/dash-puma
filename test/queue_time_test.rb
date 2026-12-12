# frozen_string_literal: true

require "test_helper"

class QueueTimeTest < Minitest::Test
  NOW_MS = 1_700_000_000_500.0

  def call(env = {}, headers = {})
    app = ->(_env) { [ 200, headers, [ "ok" ] ] }
    Dash::Puma::QueueTime.new(app, clock: -> { NOW_MS }).call(env)
  end

  def timing(env = {}, headers = {})
    call(env, headers)[1]["server-timing"]
  end

  def test_reads_dash_request_start_in_milliseconds
    assert_equal "queue;dur=500", timing("HTTP_X_DASH_REQUEST_START" => "t=1700000000000")
  end

  def test_reads_seconds_with_a_fraction
    assert_equal "queue;dur=250", timing("HTTP_X_DASH_REQUEST_START" => "t=1700000000.250")
  end

  def test_reads_a_bare_number
    assert_equal "queue;dur=100", timing("HTTP_X_DASH_REQUEST_START" => "1700000000400")
  end

  def test_reads_microseconds
    assert_equal "queue;dur=12.5", timing("HTTP_X_DASH_REQUEST_START" => "t=1700000000487500")
  end

  def test_falls_back_to_x_request_start
    assert_equal "queue;dur=300", timing("HTTP_X_REQUEST_START" => "t=1700000000200")
  end

  def test_prefers_x_dash_request_start
    env = { "HTTP_X_DASH_REQUEST_START" => "t=1700000000400", "HTTP_X_REQUEST_START" => "t=1700000000000" }

    assert_equal "queue;dur=100", timing(env)
  end

  def test_falls_back_when_x_dash_request_start_is_unreadable
    env = { "HTTP_X_DASH_REQUEST_START" => "t=soon", "HTTP_X_REQUEST_START" => "t=1700000000000" }

    assert_equal "queue;dur=500", timing(env)
  end

  # Rack joins a repeated header with ", ": the first stamp is the earliest hop.
  def test_reads_the_first_of_repeated_stamps
    assert_equal "queue;dur=500", timing("HTTP_X_REQUEST_START" => "t=1700000000000, t=1700000000400")
  end

  def test_clamps_a_future_timestamp_to_zero
    assert_equal "queue;dur=0", timing("HTTP_X_DASH_REQUEST_START" => "t=1700000009000")
  end

  def test_subtracts_the_request_body_wait
    env = { "HTTP_X_DASH_REQUEST_START" => "t=1700000000000", "puma.request_body_wait" => 120.5 }

    assert_equal "queue;dur=379.5", timing(env)
  end

  def test_a_body_wait_longer_than_the_queue_clamps_to_zero
    env = { "HTTP_X_DASH_REQUEST_START" => "t=1700000000400", "puma.request_body_wait" => 900 }

    assert_equal "queue;dur=0", timing(env)
  end

  def test_appends_to_an_existing_server_timing
    headers = { "server-timing" => "db;dur=3" }

    assert_equal "db;dur=3, queue;dur=500", timing({ "HTTP_X_DASH_REQUEST_START" => "t=1700000000000" }, headers)
  end

  def test_appends_to_an_existing_header_in_any_case
    headers = { "Server-Timing" => "db;dur=3" }

    response = call({ "HTTP_X_DASH_REQUEST_START" => "t=1700000000000" }, headers)[1]

    assert_equal({ "Server-Timing" => "db;dur=3, queue;dur=500" }, response)
  end

  def test_appends_to_an_array_valued_header
    headers = { "server-timing" => [ "db;dur=3" ] }

    assert_equal [ "db;dur=3", "queue;dur=500" ], timing({ "HTTP_X_DASH_REQUEST_START" => "t=1700000000000" }, headers)
  end

  def test_no_request_start_adds_no_server_timing
    response = call({}, { "content-type" => "text/plain" })[1]

    assert_equal({ "content-type" => "text/plain" }, response)
  end

  def test_an_unreadable_request_start_adds_no_server_timing
    assert_nil timing("HTTP_X_DASH_REQUEST_START" => "t=")
  end

  def test_passes_status_and_body_through
    status, _headers, body = call("HTTP_X_DASH_REQUEST_START" => "t=1700000000000")

    assert_equal [ 200, [ "ok" ] ], [ status, body ]
  end

  def test_the_default_clock_is_the_wall_clock_in_milliseconds
    app = ->(_env) { [ 200, {}, [] ] }
    started = (Time.now.to_f * 1000).round

    headers = Dash::Puma::QueueTime.new(app).call("HTTP_X_DASH_REQUEST_START" => "t=#{started}")[1]

    assert_operator headers["server-timing"][/dur=([\d.]+)/, 1].to_f, :<, 1000
  end
end
