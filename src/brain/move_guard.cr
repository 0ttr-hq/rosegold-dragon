require "json"
require "../tool_execution"
require "./snapshot"

module RosegoldDragon
  module Brain
    module MoveGuard
      MAX_ANCHOR_DIST   =  4.0
      MAX_VERTICAL_DIST = 24.0

      struct Result
        getter allowed : Bool
        getter reason : String?

        def initialize(@allowed : Bool, @reason : String? = nil)
        end
      end

      def self.extract_recommended_move_to(recommended : String) : {Float64, Float64, Float64}?
        match = recommended.match(/move_to\s*(\{[^}]+\})/)
        return nil unless match

        parsed = begin
          JSON.parse(match[1]).as_h?
        rescue JSON::ParseException
          nil
        end
        return nil unless parsed

        x = number_field(parsed, "x")
        y = number_field(parsed, "y")
        z = number_field(parsed, "z")
        return nil unless x && y && z

        {x, y, z}
      end

      def self.validate(
        x : Float64,
        y : Float64,
        z : Float64,
        snapshot : StateSnapshot,
        recommended : String,
        other_entities : Array(NearbyEntity) = [] of NearbyEntity,
      ) : Result
        rec_coords = extract_recommended_move_to(recommended)
        named_by_rec = !rec_coords.nil? &&
                       dist3(x, y, z, rec_coords[0], rec_coords[1], rec_coords[2]) <= MAX_ANCHOR_DIST

        return Result.new(true) if named_by_rec

        dim = snapshot.dimension.lchop("minecraft:")
        named_by_waypoint = false
        if mem = snapshot.memory
          mem.waypoints.each do |wp|
            next unless wp.dimension == dim
            if dist3(x, y, z, wp.x.to_f64, wp.y.to_f64, wp.z.to_f64) <= MAX_ANCHOR_DIST ||
               dist3(x, y, z, wp.x + 0.5, wp.y.to_f64, wp.z + 0.5) <= MAX_ANCHOR_DIST
              named_by_waypoint = true
              break
            end
          end
        end
        return Result.new(true) if named_by_waypoint

        dy = (y - snapshot.pos.y).abs
        if dy > MAX_VERTICAL_DIST
          return Result.new(false, "vertical distance #{dy.round(1)} exceeds 24 blocks and target is not named by recommended step or memory waypoint")
        end

        snapshot.nearby_blocks.each do |b|
          if dist3(x, y, z, b.x.to_f64, b.y.to_f64, b.z.to_f64) <= MAX_ANCHOR_DIST ||
             dist3(x, y, z, b.x + 0.5, b.y + 0.5, b.z + 0.5) <= MAX_ANCHOR_DIST
            return Result.new(true)
          end
        end

        if threats = snapshot.threats
          threats.each do |t|
            return Result.new(true) if dist3(x, y, z, t.x, t.y, t.z) <= MAX_ANCHOR_DIST
          end
        end

        other_entities.each do |e|
          return Result.new(true) if dist3(x, y, z, e.x, e.y, e.z) <= MAX_ANCHOR_DIST
        end

        Result.new(false, "target is not within 4 blocks of any memory waypoint, nearby_blocks, threats, or others entry")
      end

      def self.reject_execution(
        x : Float64,
        y : Float64,
        z : Float64,
        reason : String,
        recommended : String,
      ) : ToolExecution
        summary = "Rejected move_to (#{x.round(1)}, #{y.round(1)}, #{z.round(1)}): #{reason}. Follow the recommended step: #{recommended}"
        details = {
          "rejected"    => JSON::Any.new(true),
          "reason"      => JSON::Any.new(reason),
          "recommended" => JSON::Any.new(recommended),
        }
        ToolExecution.new(false, summary, details)
      end

      private def self.dist3(x1 : Float64, y1 : Float64, z1 : Float64, x2 : Float64, y2 : Float64, z2 : Float64) : Float64
        Math.sqrt((x1 - x2) ** 2 + (y1 - y2) ** 2 + (z1 - z2) ** 2)
      end

      private def self.number_field(hash : Hash(String, JSON::Any), key : String) : Float64?
        val = hash[key]?
        return nil unless val
        val.as_f? || val.as_i64?.try(&.to_f64)
      end
    end
  end
end
