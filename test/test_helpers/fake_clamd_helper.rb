require "socket"

module FakeClamdHelper
  def with_clamd_response(response)
    previous_host = ENV["CLAMD_HOST"]
    previous_port = ENV["CLAMD_PORT"]
    server = TCPServer.new("127.0.0.1", 0)
    ENV["CLAMD_HOST"] = "127.0.0.1"
    ENV["CLAMD_PORT"] = server.addr[1].to_s

    server_thread = Thread.new do
      client = server.accept
      begin
        raise "Unexpected ClamAV command" unless client.read(10) == "zINSTREAM\0"

        loop do
          chunk_size = client.read(4).unpack1("N")
          break if chunk_size.zero?

          client.read(chunk_size)
        end
        client.write("#{response}\0")
      ensure
        client.close
      end
    end

    yield
    server_thread.value
  ensure
    server&.close unless server&.closed?
    server_thread&.join
    previous_host ? ENV["CLAMD_HOST"] = previous_host : ENV.delete("CLAMD_HOST")
    previous_port ? ENV["CLAMD_PORT"] = previous_port : ENV.delete("CLAMD_PORT")
  end
end
