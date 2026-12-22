require "file_utils"
require "json"

module RosegoldDragon
  module Telemetry
    class Trace
      getter path : String

      def initialize(trace_dir : String)
        FileUtils.mkdir_p(trace_dir)
        @path = File.join(trace_dir, "trace.jsonl")
        @file = File.open(@path, "w")
        @mutex = Mutex.new
        @closed = false
      end

      def log(event : String, data) : Nil
        line = JSON.build do |json|
          json.object do
            json.field "ts", Time.utc.to_rfc3339(fraction_digits: 3)
            json.field "event", event
            json.field "data", data
          end
        end

        @mutex.synchronize do
          return if @closed
          @file.puts(line)
          @file.flush
        end
      end

      def close : Nil
        @mutex.synchronize do
          return if @closed
          @file.flush
          @file.close
          @closed = true
        end
      end
    end
  end
end
