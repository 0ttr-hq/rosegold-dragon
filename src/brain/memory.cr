require "json"

module RosegoldDragon
  module Brain
    struct Waypoint
      include JSON::Serializable

      getter name : String
      getter dimension : String
      getter x : Int32
      getter y : Int32
      getter z : Int32

      def initialize(@name : String, @dimension : String, @x : Int32, @y : Int32, @z : Int32)
      end
    end

    class Memory
      MAX_WAYPOINTS = 6
      PINNED_NAMES  = Set{"home_portal", "nether_portal", "fortress", "spawner"}

      def initialize
        @waypoints = Hash(String, Waypoint).new
      end

      def initialize(pull : JSON::PullParser)
        @waypoints = Hash(String, Waypoint).new
        pull.read_object do |name|
          dim = ""
          x = 0
          y = 0
          z = 0
          pull.read_object do |field|
            case field
            when "dimension" then dim = pull.read_string
            when "x"         then x = pull.read_int.to_i32
            when "y"         then y = pull.read_int.to_i32
            when "z"         then z = pull.read_int.to_i32
            else                  pull.skip
            end
          end
          set(name, dim, x, y, z)
        end
      end

      def set(name : String, dimension : String, x : Int32, y : Int32, z : Int32) : Waypoint
        clean_dim = dimension.lchop("minecraft:")
        wp = Waypoint.new(name: name, dimension: clean_dim, x: x, y: y, z: z)

        if @waypoints.has_key?(name)
          @waypoints[name] = wp
          return wp
        end

        if @waypoints.size >= MAX_WAYPOINTS
          evict_key = @waypoints.keys.find { |k| !PINNED_NAMES.includes?(k) } || @waypoints.keys.first
          @waypoints.delete(evict_key)
        end

        @waypoints[name] = wp
        wp
      end

      def get(name : String) : Waypoint?
        @waypoints[name]?
      end

      def has?(name : String) : Bool
        @waypoints.has_key?(name)
      end

      def delete(name : String) : Waypoint?
        @waypoints.delete(name)
      end

      def size : Int32
        @waypoints.size
      end

      def empty? : Bool
        @waypoints.empty?
      end

      def waypoints : Array(Waypoint)
        @waypoints.values
      end

      def to_hash : Hash(String, Waypoint)
        @waypoints.dup
      end

      def dup : Memory
        copy = Memory.new
        @waypoints.each do |name, wp|
          copy.set(name, wp.dimension, wp.x, wp.y, wp.z)
        end
        copy
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          @waypoints.each do |name, wp|
            json.field name do
              json.object do
                json.field "dimension", wp.dimension
                json.field "x", wp.x
                json.field "y", wp.y
                json.field "z", wp.z
              end
            end
          end
        end
      end
    end
  end
end
