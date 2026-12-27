require 'socket'

module Annotator
  module Mgrep
    class Client
      CONNECT_TIMEOUT = 2 # seconds
      MAX_ATTEMPTS = 3
      CONNECTION_ERRORS = [SystemCallError, SocketError, IOError].freeze

      def initialize(host, port, alt_host, alt_port, logger=nil)
        @socket = nil
        @logger = logger || (Kernel.const_defined?("LOGGER") ? Kernel.const_get("LOGGER") : Logger.new(STDOUT))
        @servers = [[host, port.to_i], [alt_host, alt_port.to_i]].shuffle

        self.annotate("init", true, true)
      end

      def close()
        @socket&.close
        @socket = nil
      end

      def annotate(text, longword, wholeword=true)
        begin
          text = text.upcase.gsub("\n", " ")
        rescue ArgumentError => e
          # NCBO-1230 - Annotation failure after repeated calls
          text = text.encode('UTF-8', 'binary', invalid: :replace, undef: :replace, replace: '')
          text = text.upcase.gsub("\n", " ")
        end

        return AnnotatedText.new(text, []) if text.strip.empty?

        AnnotatedText.new(text, request(message(text, longword, wholeword)))
      end

      def message(text, longword, wholeword)
        flags = "A"
        flags += longword ? "Y" : "N" 
        flags += wholeword ? "Y" : "N" 
        message = flags + text + "\n"
        return message.encode("utf-8")
      end

      private

      # Sends a message and returns the annotations in the reply. If the connection
      # fails at any point, e.g. because mgrep is being restarted, the whole message
      # is sent again to the other server.
      def request(message)
        attempts = 0
        begin
          @socket ||= connect(*@servers.first)
          @socket.write(message)
          read_annotations
        rescue *CONNECTION_ERRORS => e
          failed = @servers.first.join(":")
          close
          @servers.rotate!
          attempts += 1
          if attempts == MAX_ATTEMPTS
            raise StandardError, "Unable to establish mgrep connection to #{@servers.map { |s| s.join(':') }.join(' or ')} due to exception #{e.class}: #{e.message}"
          end
          @logger.error("Request to mgrep host #{failed} failed: #{e.class}: #{e.message}. Now trying #{@servers.first.join(':')}...")
          retry
        end
      end

      def connect(host, port)
        socket = Socket.tcp(host, port, connect_timeout: CONNECT_TIMEOUT)
        socket.binmode
        socket
      end

      # A reply ends with an empty line
      def read_annotations
        annotations = []
        until (line = @socket.readline("\n", chomp: true)).empty?
          fields = line.split("\t")
          annotations << fields if fields.length > 1
        end
        annotations
      end

    end
  end
end
