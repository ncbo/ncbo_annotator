require "logger"
require "minitest/autorun"
require "stringio"
require "timeout"

require_relative "../lib/ncbo_annotator/mgrep/mgrep"

# Tests how the client deals with failing connections, using fake mgrep servers.
# Runs on its own, without the backend services.
class TestMgrepClientConnection < Minitest::Test
  BANNER = "mgrep\n4\n"
  MATCH = "-123\t1\t8\tMELANOMA\n"

  def setup
    @servers = []
    @log = StringIO.new
  end

  def teardown
    @servers.each(&:close)
  end

  # Starts a server that calls the block for each request with the socket, the
  # request and the number of requests seen so far on all connections.
  # Returns its port and the list of requests.
  def mgrep_server
    server = TCPServer.new("127.0.0.1", 0)
    @servers << server
    requests = []
    Thread.new do
      loop do
        socket = server.accept
        socket.write(BANNER)
        while !socket.closed? && (request = socket.gets)
          requests << request
          yield(socket, request, requests.length)
        end
        socket.close
      end
    rescue IOError, SystemCallError
      # server was closed
    end
    [server.addr[1], requests]
  end

  def healthy_server
    mgrep_server { |socket, request| socket.write(request.include?("MELANOMA") ? "#{MATCH}\n" : "\n") }
  end

  def closed_port
    server = TCPServer.new("127.0.0.1", 0)
    server.addr[1]
  ensure
    server.close
  end

  # The timeouts here and in matches fail a test instead of hanging the suite
  def client(port, alt_port)
    Timeout.timeout(5) { Annotator::Mgrep::Client.new("127.0.0.1", port, "127.0.0.1", alt_port, Logger.new(@log)) }
  end

  def matches(client, text = "melanoma")
    Timeout.timeout(5) { client.annotate(text, true).to_enum.map(&:value) }
  end

  def test_connects_to_the_server_that_is_up
    port, = healthy_server
    down = closed_port
    10.times do
      c = client(down, port)
      assert_equal ["MELANOMA"], matches(c)
      c.close
    end
  end

  def test_retries_on_the_other_server_when_connection_drops
    # answers the client's initial request, then goes away in the middle of a reply
    dropping_port, dropped = mgrep_server do |socket, _request, count|
      if count == 1
        socket.write("\n")
      else
        socket.write(MATCH)
        socket.close
      end
    end
    healthy_port, = healthy_server

    # The client starts with a random server
    c = client(dropping_port, healthy_port)
    50.times do
      break if dropped.length == 1

      c.close
      c = client(dropping_port, healthy_port)
    end
    assert_equal 1, dropped.length, "client never picked the dropping server"

    assert_equal ["MELANOMA"], matches(c)
    assert_equal 2, dropped.length
    assert_match(/failed: EOFError/, @log.string)
    c.close
  end

  def test_raises_when_no_server_answers
    port, = mgrep_server { |socket| socket.close }
    error = assert_raises(StandardError) { client(port, closed_port) }
    assert_match(/Unable to establish mgrep connection/, error.message)
  end

  def test_blank_text
    port, requests = healthy_server
    c = client(port, port)
    assert_empty matches(c, " \n ")
    assert_equal 1, requests.length
    c.close
  end

  def test_reads_large_replies_and_keeps_requests_apart
    port, = mgrep_server do |socket, request|
      socket.write(request.include?("MANY") ? "#{"7\t1\t4\tMANY\n" * 20_000}\n" : "\n")
    end
    c = client(port, port)
    assert_equal 20_000, matches(c, "many").length
    assert_empty matches(c, "none")
    c.close
  end
end
