require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../telemetry/trace"
require "./inventory_mgr"
require "./safety"

module RosegoldDragon
  module Skills
    module Build
      CARDINAL_DIRS = [{1, 0}, {-1, 0}, {0, 1}, {0, -1}]

      # Pure testable shelter check:
      # True iff: solid floor at (x, y-1, z), solid roof at (x, y+2, z) or (x, y+3, z),
      # and all 4 cardinal directions (±x, ±z) have solid wall blocks at both y and y+1
      # within 2 blocks (no open doorway/gap for mobs).
      def self.enclosed_shelter?(world : Nav::WorldView, feet : Nav::BlockPos) : Bool
        floor_pos = feet.plus(0, -1, 0)
        return false unless world.solid?(floor_pos)
        return false if Nav::Hazards.hazard?(world.block_name(floor_pos))

        roof_ok = world.solid?(feet.x, feet.y + 2, feet.z) || world.solid?(feet.x, feet.y + 3, feet.z)
        return false unless roof_ok

        CARDINAL_DIRS.all? do |dx, dz|
          sealed_lower = (1..2).any? { |d| world.solid?(feet.x + dx * d, feet.y, feet.z + dz * d) }
          sealed_upper = (1..2).any? { |d| world.solid?(feet.x + dx * d, feet.y + 1, feet.z + dz * d) }
          sealed_lower && sealed_upper
        end
      end

      def self.staircase_seal_positions(feet : Nav::BlockPos, dx : Int32, dz : Int32) : Array(Nav::BlockPos)
        [feet.plus(-dx, 1, -dz), feet.plus(-dx, 2, -dz)]
      end

      def self.seal_staircase_behind(bot, feet : Nav::BlockPos, dx : Int32, dz : Int32) : Int32
        placed = 0
        staircase_seal_positions(feet, dx, dz).each do |pos|
          if needs_block?(bot, pos)
            placed += 1 if place_block_at(bot, pos)
          end
        end
        placed
      end

      def self.build_shelter(bot, trace : Telemetry::Trace? = nil) : ToolExecution
        Safety.check_and_react(bot, trace)
        world = Nav::RosegoldWorldView.new(bot)
        feet_vec = bot.location.block
        feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)

        if enclosed_shelter?(world, feet)
          return ToolExecution.new(
            true,
            "Already inside an enclosed shelter at #{feet}",
            {
              "enclosed"      => JSON::Any.new(true),
              "blocks_placed" => JSON::Any.new(0_i64),
              "strategy"      => JSON::Any.new("existing"),
            },
          )
        end

        # Center the bot on its current block so walls placed at ±1 do not collide with player AABB
        begin
          bot.move_to(feet_vec.centered_floor, stuck_timeout_ticks: 20)
        rescue Rosegold::Physics::MovementStuck
          # Continue from current spot
        end

        feet_vec = bot.location.block
        feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)

        inv = InventoryMgr.snapshot_inventory(bot)
        scaffold_count = InventoryMgr.total_scaffold_count(inv)
        blocks_placed = 0
        strategy = "hut"

        if scaffold_count >= 10
          blocks_placed += build_surface_hut(bot, feet)
          enclosed = enclosed_shelter?(world, current_feet_pos(bot))
          unless enclosed
            strategy = "dig_down_fallback"
            blocks_placed += build_dig_down_shelter(bot)
          end
        else
          strategy = "dig_down"
          blocks_placed += build_dig_down_shelter(bot)
        end

        final_feet = current_feet_pos(bot)
        enclosed = enclosed_shelter?(world, final_feet)

        details = {
          "enclosed"      => JSON::Any.new(enclosed),
          "blocks_placed" => JSON::Any.new(blocks_placed.to_i64),
          "strategy"      => JSON::Any.new(strategy),
          "pos"           => JSON::Any.new({
            "x" => JSON::Any.new(final_feet.x.to_i64),
            "y" => JSON::Any.new(final_feet.y.to_i64),
            "z" => JSON::Any.new(final_feet.z.to_i64),
          }),
        }
        summary = enclosed ? "Built enclosed shelter (#{strategy}, placed=#{blocks_placed}) at #{final_feet}" : "Failed to enclose shelter (#{strategy}, placed=#{blocks_placed}) at #{final_feet}"
        ToolExecution.new(enclosed, summary, details)
      end

      private def self.current_feet_pos(bot) : Nav::BlockPos
        v = bot.location.block
        Nav::BlockPos.new(v.x, v.y, v.z)
      end

      private def self.build_surface_hut(bot, feet : Nav::BlockPos) : Int32
        placed = 0

        # Ensure floor beneath each cardinal wall block so we can place walls onto it
        CARDINAL_DIRS.each do |dx, dz|
          wall_floor = feet.plus(dx, -1, dz)
          if needs_block?(bot, wall_floor)
            placed += 1 if place_block_at(bot, wall_floor)
          end
        end

        # Build 2-high cardinal walls at y and y+1
        [0, 1].each do |dy|
          CARDINAL_DIRS.each do |dx, dz|
            target = feet.plus(dx, dy, dz)
            if needs_block?(bot, target)
              placed += 1 if place_block_at(bot, target)
            end
          end
        end

        # Build roof anchor at (1, 2, 0) then cap overhead at (0, 2, 0)
        roof_anchor = feet.plus(1, 2, 0)
        if needs_block?(bot, roof_anchor)
          placed += 1 if place_block_at(bot, roof_anchor)
        end

        roof = feet.plus(0, 2, 0)
        if needs_block?(bot, roof)
          placed += 1 if place_block_at(bot, roof)
        end

        placed
      end

      private def self.build_dig_down_shelter(bot) : Int32
        world = Nav::RosegoldWorldView.new(bot)
        dug = 0

        3.times do
          break unless bot.connected? && !bot.dead?
          feet = current_feet_pos(bot)
          below = feet.plus(0, -1, 0)
          below2 = feet.plus(0, -2, 0)

          break unless Nav::Hazards.safe_to_dig?(world, below)
          # Never dig if block below that is lava or void
          break if Nav::Hazards.void?(world, below2.y) || Nav::Hazards.lethal?(world.block_name(below2))

          blk = bot.block_at(Rosegold::Vec3i.new(below.x, below.y, below.z))
          break unless blk && !Nav::WorldView.non_solid_block?(blk.name)

          InventoryMgr.equip_best_tool(bot, blk.name)
          break unless mine_block_confirmed(bot, Rosegold::Vec3i.new(below.x, below.y, below.z), blk.name)
          dug += 1
          bot.wait_ticks(8) if bot.connected?
        end

        # Cap overhead at (0, 2, 0)
        placed = 0
        feet = current_feet_pos(bot)
        roof = feet.plus(0, 2, 0)
        if needs_block?(bot, roof)
          placed += 1 if place_block_at(bot, roof)
        end
        placed
      end

      private def self.needs_block?(bot, pos : Nav::BlockPos) : Bool
        blk = bot.block_at(Rosegold::Vec3i.new(pos.x, pos.y, pos.z))
        blk.nil? || Nav::WorldView.non_solid_block?(blk.name)
      end

      private def self.place_block_at(bot, target : Nav::BlockPos) : Bool
        return false unless bot.connected?
        return true unless needs_block?(bot, target)
        return false unless InventoryMgr.pick_scaffold_block(bot)

        support = find_support(bot, target)
        return false unless support
        against, face = support

        bot.stop_digging
        bot.wait_tick if bot.connected?
        bot.place_block_against(against, face)
        bot.wait_ticks(3) if bot.connected?

        !needs_block?(bot, target)
      end

      private def self.find_support(bot, target : Nav::BlockPos) : {Rosegold::Vec3i, BlockFace}?
        candidates = [
          {0, -1, 0, BlockFace::Top},
          {1, 0, 0, BlockFace::West},
          {-1, 0, 0, BlockFace::East},
          {0, 0, 1, BlockFace::North},
          {0, 0, -1, BlockFace::South},
          {0, 1, 0, BlockFace::Bottom},
        ]
        candidates.each do |dx, dy, dz, face|
          vec = Rosegold::Vec3i.new(target.x + dx, target.y + dy, target.z + dz)
          blk = bot.block_at(vec)
          next unless blk
          next if Nav::WorldView.non_solid_block?(blk.name)
          return {vec, face}
        end
        nil
      end

      private def self.mine_block_confirmed(bot, target : Rosegold::Vec3i, expected_name : String) : Bool
        current = bot.block_at(target)
        return true if current.nil? || current.name == "air" || current.name != expected_name

        bot.look_at(target.centered_3d)
        est_ticks = begin
          bot.estimated_break_ticks(expected_name)
        rescue
          80
        end
        max_ticks = est_ticks + 25
        broken = false

        begin
          bot.start_digging
          max_ticks.times do
            break unless bot.connected?
            bot.wait_tick
            check = bot.block_at(target)
            if check.nil? || check.name == "air" || check.name != expected_name
              broken = true
              break
            end
          end
        ensure
          bot.stop_digging if bot.connected?
        end
        bot.wait_tick if bot.connected?
        broken
      end
    end
  end
end
