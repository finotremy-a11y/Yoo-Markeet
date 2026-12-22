require "test_helper"

class ApplicationCable::ConnectionTest < ActionCable::Connection::TestCase
  test "a signed session identifies the connected user" do
    session = users(:one).sessions.create!
    cookies.signed[:session_id] = session.id

    connect

    assert_equal users(:one), connection.current_user
  end

  test "a connection without a session is rejected" do
    assert_reject_connection { connect }
  end

  test "an unsigned session cannot identify a user" do
    cookies[:session_id] = users(:one).sessions.create!.id

    assert_reject_connection { connect }
  end

  test "expired signed sessions cannot establish a connection" do
    session = users(:one).sessions.create!(created_at: 31.days.ago)
    cookies.signed[:session_id] = session.id

    assert_reject_connection { connect }
  end
end

class ActionCableWebSocketCompatibilityTest < ActiveSupport::TestCase
  test "the Action Cable socket completes a standard handshake and transmits text" do
    output = []
    events = []
    target = Object.new
    target.define_singleton_method(:on_open) { events << :open }
    target.define_singleton_method(:on_close) { |*| events << :close }
    target.define_singleton_method(:on_error) { |message| raise message }
    env = {
      "REQUEST_METHOD" => "GET", "HTTP_HOST" => "localhost", "REQUEST_URI" => "/cable",
      "rack.url_scheme" => "http", "HTTP_CONNECTION" => "Upgrade", "HTTP_UPGRADE" => "websocket",
      "HTTP_SEC_WEBSOCKET_VERSION" => "13", "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ==",
      "HTTP_SEC_WEBSOCKET_PROTOCOL" => "actioncable-v1-json",
      "stream.send" => ->(data) { output << data }
    }
    socket = ActionCable::Connection::ClientSocket.new(env, target, Object.new, [ "actioncable-v1-json" ])
    socket.start_driver

    assert socket.alive?
    assert_equal [ :open ], events
    assert_includes output.first, "101 Switching Protocols"
    assert_includes output.first, "Sec-WebSocket-Protocol: actioncable-v1-json"
    assert_includes output.first, "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
    assert socket.transmit('{"type":"welcome"}')
    assert_includes output.last, '{"type":"welcome"}'
    assert_equal "actioncable-v1-json", socket.protocol
  end
end
