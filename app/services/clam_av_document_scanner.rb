require "open3"

require "socket"
require "timeout"

class ClamAvDocumentScanner
  CHUNK_SIZE = 64 * 1024
  CONNECT_TIMEOUT_SECONDS = 5
  SCAN_TIMEOUT_SECONDS = 60

  def self.scan(blob)
    blob.open { |file| scan_file(file) }
  rescue ArgumentError, IOError, KeyError, SocketError, SystemCallError, Timeout::Error
    :scanner_unavailable
  end

  def self.scan_file(file)
    Timeout.timeout(SCAN_TIMEOUT_SECONDS) do
      Socket.tcp(
        ENV.fetch("CLAMD_HOST"),
        Integer(ENV.fetch("CLAMD_PORT", "3310")),
        connect_timeout: CONNECT_TIMEOUT_SECONDS
      ) do |socket|
        socket.write("zINSTREAM\0")
        stream_file(socket, file)
        parse_response(socket.gets("\0"))
      end
    end
  end

  def self.stream_file(socket, file)
    while (chunk = file.read(CHUNK_SIZE))
      socket.write([ chunk.bytesize ].pack("N"))
      socket.write(chunk)
    end
    socket.write([ 0 ].pack("N"))
  end

  def self.parse_response(response)
    return :scanner_error unless response&.end_with?("\0")
    return :clean if response == "stream: OK\0"
    return :infected if response.start_with?("stream: ") && response.end_with?(" FOUND\0")

    :scanner_error
  end

  private_class_method :scan_file, :stream_file, :parse_response
end
