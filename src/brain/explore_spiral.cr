module RosegoldDragon
  module Brain
    module ExploreSpiral
      DIRECTIONS = ["east", "south", "west", "north"]
      DELTAS     = [{1, 0}, {0, 1}, {-1, 0}, {0, -1}]

      struct LegStep
        getter direction : String
        getter dx : Int32
        getter dz : Int32
        getter leg_index : Int32
        getter leg_length : Int32
        getter step_in_leg : Int32

        def initialize(
          @direction : String,
          @dx : Int32,
          @dz : Int32,
          @leg_index : Int32,
          @leg_length : Int32,
          @step_in_leg : Int32,
        )
        end
      end

      # Expanding square spiral with leg lengths 1, 1, 2, 2, 3, 3, ...
      def self.step_at(step_index : Int32) : LegStep
        idx = Math.max(0, step_index)
        leg = 0
        remaining = idx

        loop do
          leg_len = (leg // 2) + 1
          if remaining < leg_len
            dir_idx = leg % DIRECTIONS.size
            dx, dz = DELTAS[dir_idx]
            return LegStep.new(
              direction: DIRECTIONS[dir_idx],
              dx: dx,
              dz: dz,
              leg_index: leg,
              leg_length: leg_len,
              step_in_leg: remaining,
            )
          end
          remaining -= leg_len
          leg += 1
        end
      end

      # Returns the first step index of the next leg so blocked moves turn 90 degrees.
      def self.next_leg_start(step_index : Int32) : Int32
        idx = Math.max(0, step_index)
        leg = 0
        leg_start = 0

        loop do
          leg_len = (leg // 2) + 1
          if idx < leg_start + leg_len
            return leg_start + leg_len
          end
          leg_start += leg_len
          leg += 1
        end
      end

      # Cumulative target coordinates across steps 0..step_index from origin.
      def self.target_at(origin_x : Int32, origin_z : Int32, step_index : Int32, distance : Int32) : {Int32, Int32, String}
        x = origin_x
        z = origin_z
        last_dir = DIRECTIONS[0]
        0.upto(Math.max(0, step_index)) do |i|
          step = step_at(i)
          x += step.dx * distance
          z += step.dz * distance
          last_dir = step.direction
        end
        {x, z, last_dir}
      end

      def self.direction_delta(direction : String) : {Int32, Int32}?
        case direction.downcase
        when "east"  then {1, 0}
        when "south" then {0, 1}
        when "west"  then {-1, 0}
        when "north" then {0, -1}
        else              nil
        end
      end

      def self.distance_from_origin(x : Float64, z : Float64, origin_x : Float64, origin_z : Float64) : Float64
        Math.hypot(x - origin_x, z - origin_z)
      end
    end
  end
end
