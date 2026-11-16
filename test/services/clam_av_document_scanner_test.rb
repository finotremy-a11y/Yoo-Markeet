require "test_helper"
require "socket"
require "tempfile"

class ClamAvDocumentScannerTest < ActiveSupport::TestCase
  test "streams documents to ClamAV and returns clean" do
    content = "safe document" * 10_000
    result, scanned_content = scan_with_response("stream: OK", content)

    assert_equal :clean, result
    assert_equal content, scanned_content
  end

  test "returns infected when ClamAV finds a signature" do
    result, = scan_with_response("stream: Eicar-Signature FOUND", "infected test content")

    assert_equal :infected, result
  end

  test "returns scanner error for an invalid ClamAV response" do
    result, = scan_with_response("stream: INSTREAM size limit exceeded ERROR", "sample")

    assert_equal :scanner_error, result
  end

  test "fails closed when the ClamAV host is not configured" do
    previous_host = ENV.delete("CLAMD_HOST")

    assert_equal :scanner_unavailable, scan_blob("sample")
  ensure
    ENV["CLAMD_HOST"] = previous_host if previous_host
  end

  private

  def scan_with_response(response, content)
    previous_host = ENV["CLAMD_HOST"]
    previous_port = ENV["CLAMD_PORT"]
    server = TCPServer.new("127.0.0.1", 0)
    received_content = +""
    ENV["CLAMD_HOST"] = "127.0.0.1"
    ENV["CLAMD_PORT"] = server.addr[1].to_s

    server_thread = Thread.new do
      client = server.accept
      begin
        raise "Unexpected ClamAV command" unless client.read(10) == "zINSTREAM\0"

        loop do
          chunk_size = client.read(4).unpack1("N")
          break if chunk_size.zero?

          received_content << client.read(chunk_size)
        end

        client.write("#{response}\0")
      ensure
        client.close
      end
    end

    result = scan_blob(content)
    server_thread.value
    [ result, received_content ]
  ensure
    server&.close unless server&.closed?
    server_thread&.join
    previous_host ? ENV["CLAMD_HOST"] = previous_host : ENV.delete("CLAMD_HOST")
    previous_port ? ENV["CLAMD_PORT"] = previous_port : ENV.delete("CLAMD_PORT")
  end

  def scan_blob(content)
    Tempfile.create("clamav-document") do |file|
      file.write(content)
      file.flush
      file.rewind
      blob = Object.new
      blob.define_singleton_method(:open) { |&block| block.call(file) }

      ClamAvDocumentScanner.scan(blob)
    end
  end
end
