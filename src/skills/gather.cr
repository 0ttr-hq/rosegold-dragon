require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "./inventory_mgr"
require "./safety"

module RosegoldDragon
  module Skills
    module Gather
      LEAF_BLOCK_SUFFIXES = ["_leaves"]

      def self.run(
        bot,
        name : String,
        count : Int32,
        max_radius : Int32 = 48,
        trace : Telemetry::Trace? = nil,
      ) : ToolExecution
        clean = name.lchop("minecraft:")
        any_log = clean == "log" || clean == "any_log"
        want_cobble = clean == "cobblestone" || clean == "stone"
        want_berries = clean == "sweet_berry_bush" || clean == "sweet_berries"
        inv_key = if want_cobble
                    "cobblestone"
                  elsif want_berries
                    "sweet_berries"
                  else
                    clean
                  end

        search_blocks = if any_log
                          InventoryMgr::WOOD_LOGS
                        elsif want_cobble
                          ["stone", "cobblestone"]
                        elsif want_berries
                          ["sweet_berry_bush"]
                        else
                          [clean]
                        end

        inv_before = count_target(bot, inv_key, any_log)
        target_total = inv_before + count
        broken_count = 0
        attempts = 0
        max_attempts = Math.max(count * 4, 14)
        staircase_dug = false
        deadline = Time.instant + 75.seconds

        while bot.connected? && !bot.dead? && count_target(bot, inv_key, any_log) < target_total && attempts < max_attempts && Time.instant < deadline
          attempts += 1
          Safety.check_and_react(bot, trace)
          break unless bot.connected? && !bot.dead?

          candidates = find_candidates(bot, search_blocks, max_radius)

          if candidates.empty? && want_cobble && !staircase_dug
            staircase_dug = true
            dig_staircase_for_stone(bot, trace)
            candidates = find_candidates(bot, search_blocks, max_radius)
          end

          break if candidates.empty?

          loc = bot.location
          candidates.sort_by! do |snap|
            dy = (snap.position.y - loc.y.floor).abs
            horiz = Math.hypot((snap.position.x + 0.5) - loc.x, (snap.position.z + 0.5) - loc.z)
            reachable_tier = dy <= 3 ? 0 : 1
            {reachable_tier, horiz + dy * 2.0, snap.position.y}
          end

          target_snap = candidates.first
          target = target_snap.position

          approached = approach_target(bot, target, trace)
          unless approached
            clear_obstructing_leaves(bot)
            approached = approach_target(bot, target, trace)
          end
          next unless approached

          InventoryMgr.equip_best_tool(bot, target_snap.name)

          if mine_block_confirmed(bot, target, target_snap.name)
            broken_count += 1
            collect_drops(bot, target, inv_key, any_log, target_total)
          else
            clear_obstructing_leaves(bot)
          end
        end

        inv_after = count_target(bot, inv_key, any_log)
        collected = inv_after - inv_before
        ok = collected >= count

        details = {
          "block_name"       => JSON::Any.new(clean),
          "requested"        => JSON::Any.new(count.to_i64),
          "collected"        => JSON::Any.new(collected.to_i64),
          "broken_count"     => JSON::Any.new(broken_count.to_i64),
          "inventory_before" => JSON::Any.new(inv_before.to_i64),
          "inventory_after"  => JSON::Any.new(inv_after.to_i64),
          "attempts"         => JSON::Any.new(attempts.to_i64),
        }
        summary = "Gathered #{collected}/#{count} #{clean} (broken=#{broken_count}, total=#{inv_after})"
        ToolExecution.new(ok, summary, details)
      end

      private def self.count_target(bot, clean : String, any_log : Bool) : Int32
        if any_log
          InventoryMgr::WOOD_LOGS.sum { |l| bot.inventory.count(l) }
        else
          bot.inventory.count(clean)
        end
      end

      private def self.find_candidates(bot, names : Array(String), max_radius : Int32)
        per_limit = names.size > 1 ? 8 : 24
        results = [] of Rosegold::Bot::BlockSnapshot
        names.each do |bname|
          bot.find_blocks(bname, radius: max_radius, limit: per_limit).each do |snap|
            results << snap
          end
        end
        results
      end

      private def self.approach_target(bot, target : Rosegold::Vec3i, trace : Telemetry::Trace?) : Bool
        center = target.centered_3d
        return true if (center - bot.eyes).length <= 4.0

        # Prefer 3D A* when target is further than immediate reach
        if (center - bot.eyes).length > 4.2
          goal = Nav::BlockPos.new(target.x, target.y, target.z)
          opts = Nav::PathOptions.new(
            allow_dig: true,
            allow_bridge: false,
            allow_pillar: false,
            max_nodes: 2500,
            max_radius: 48,
            goal_tolerance: 2,
          )
          Nav::Executor.navigate_to(bot, goal, trace, opts)
          return true if (center - bot.eyes).length <= 4.3
        end

        # Direct close-range approach fallback
        3.times do
          loc = bot.location
          return true if (center - bot.eyes).length <= 4.0

          dx = loc.x - (target.x + 0.5)
          dz = loc.z - (target.z + 0.5)
          horiz = Math.hypot(dx, dz)

          goal_vec = if horiz > 2.2
                       scale = 2.0 / horiz
                       Rosegold::Vec3d.new(target.x + 0.5 + dx * scale, loc.y, target.z + 0.5 + dz * scale)
                     else
                       target.centered_floor.with_y(loc.y)
                     end

          begin
            bot.move_to(goal_vec, stuck_timeout_ticks: 25)
          rescue Rosegold::Physics::MovementStuck
            clear_obstructing_leaves(bot)
            nudge_unstuck(bot)
          end

          return true if (center - bot.eyes).length <= 4.3
        end

        (center - bot.eyes).length <= 4.5
      end

      # Digs a safe 1x2 staircase downward (checking hazards before every dig) until hitting stone.
      private def self.dig_staircase_for_stone(bot, trace : Telemetry::Trace?) : Bool
        world = Nav::RosegoldWorldView.new(bot)
        dx = 1
        dz = 0

        16.times do
          break unless bot.connected? && !bot.dead?
          Safety.check_and_react(bot, trace)

          # Check if stone is now visible nearby
          return true unless bot.find_blocks("stone", radius: 6, limit: 1).empty?

          feet_vec = bot.location.block
          feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
          next_col = feet.plus(dx, -1, dz)

          # Ensure landing floor below next_col is solid and not hazardous/void
          landing_floor = next_col.plus(0, -1, 0)
          break if Nav::Hazards.void?(world, landing_floor.y)
          floor_blk = world.block_name(landing_floor)
          break unless floor_blk && world.solid?(landing_floor) && !Nav::Hazards.hazard?(floor_blk)

          # Dig head clearance (dx, 1, dz), mid (dx, 0, dz), and step-down (dx, -1, dz)
          cells = [
            feet.plus(dx, 1, dz),
            feet.plus(dx, 0, dz),
            next_col,
          ]

          safe = cells.all? do |c|
            blk_name = world.block_name(c)
            next false unless blk_name
            next false if Nav::Hazards.hazard?(blk_name)
            world.passable?(c) || Nav::Hazards.safe_to_dig?(world, c)
          end
          break unless safe

          cells.each do |c|
            vec = Rosegold::Vec3i.new(c.x, c.y, c.z)
            blk = bot.block_at(vec)
            next unless blk && !Nav::WorldView.non_solid_block?(blk.name)
            if blk.name == "stone" || blk.name == "cobblestone"
              return true
            end
            InventoryMgr.equip_best_tool(bot, blk.name)
            mine_block_confirmed(bot, vec, blk.name)
          end

          # Step down into the dug staircase
          begin
            bot.move_to(Rosegold::Vec3d.new(next_col.x + 0.5, next_col.y.to_f64, next_col.z + 0.5), stuck_timeout_ticks: 25)
          rescue Rosegold::Physics::MovementStuck
            break
          end
        end

        !bot.find_blocks("stone", radius: 8, limit: 1).empty?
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

      private def self.collect_drops(bot, target : Rosegold::Vec3i, clean : String, any_log : Bool, target_total : Int32) : Nil
        begin
          bot.move_to(target.centered_floor.with_y(bot.location.y), stuck_timeout_ticks: 20)
        rescue Rosegold::Physics::MovementStuck
          # Continue to item scan
        end

        15.times do
          break unless bot.connected?
          break if count_target(bot, clean, any_log) >= target_total

          if item_ent = bot.nearest_entity(max_distance: 5.0) { |e| e.type == "item" }
            begin
              bot.move_to(item_ent.position.with_y(bot.location.y), stuck_timeout_ticks: 15)
            rescue Rosegold::Physics::MovementStuck
              bot.wait_tick
            end
          else
            bot.wait_tick
          end
        end
      end

      private def self.clear_obstructing_leaves(bot) : Nil
        feet = bot.location.block
        offsets = [
          {0, 1, 0}, {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
          {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
        ]
        offsets.each do |dx, dy, dz|
          pos = feet.plus(dx, dy, dz)
          blk = bot.block_at(pos)
          next unless blk
          next unless LEAF_BLOCK_SUFFIXES.any? { |suffix| blk.name.ends_with?(suffix) }
          mine_block_confirmed(bot, pos, blk.name)
        end
      end

      private def self.nudge_unstuck(bot) : Nil
        bot.start_jump
        bot.wait_ticks(4) if bot.connected?
        loc = bot.location
        yaw_rad = (bot.yaw.to_f64 + 90.0) * Math::PI / 180.0
        side = Rosegold::Vec3d.new(loc.x - Math.sin(yaw_rad) * 1.5, loc.y, loc.z + Math.cos(yaw_rad) * 1.5)
        begin
          bot.move_to(side, stuck_timeout_ticks: 15)
        rescue Rosegold::Physics::MovementStuck
          bot.wait_ticks(4) if bot.connected?
        ensure
          bot.stop_jump if bot.connected?
        end
      end
    end
  end
end
