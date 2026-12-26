require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "../brain/memory"
require "./inventory_mgr"
require "./safety"
require "./build"

module RosegoldDragon
  module Skills
    module Nether
      struct ScanResult
        getter fortress_pos : Nav::BlockPos?
        getter spawner_pos : Nav::BlockPos?
        getter bastion_pos : Nav::BlockPos?

        def initialize(
          @fortress_pos : Nav::BlockPos? = nil,
          @spawner_pos : Nav::BlockPos? = nil,
          @bastion_pos : Nav::BlockPos? = nil,
        )
        end
      end

      TUNNEL_MIN_Y = 40
      TUNNEL_MAX_Y = 90
      CARDINALS    = ["north", "east", "south", "west"]

      def self.direction_delta(direction : String) : {Int32, Int32}
        case direction.downcase
        when "north" then {0, -1}
        when "south" then {0, 1}
        when "east"  then {1, 0}
        when "west"  then {-1, 0}
        else              {0, -1}
        end
      end

      def self.rotate_clockwise(direction : String) : String
        idx = CARDINALS.index(direction.downcase) || 0
        CARDINALS[(idx + 1) % 4]
      end

      def self.clamp_tunnel_y(y : Int32) : Int32
        y.clamp(TUNNEL_MIN_Y, TUNNEL_MAX_Y)
      end

      def self.tunnel_peek_lava(world : Nav::WorldView, next_pos : Nav::BlockPos) : Array(Nav::BlockPos)
        offsets = [
          {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
          {0, 1, 0}, {0, 2, 0},
        ]
        hits = [] of Nav::BlockPos
        offsets.each do |dx, dy, dz|
          cand = next_pos.plus(dx, dy, dz)
          name = world.block_name(cand).try(&.lchop("minecraft:"))
          hits << cand if name == "lava" || name == "flowing_lava"
        end
        hits
      end

      def self.scan_fortress_view(
        world : Nav::WorldView,
        center : Nav::BlockPos,
        radius : Int32 = 32,
      ) : ScanResult
        bricks = [] of Nav::BlockPos
        spawners = [] of Nav::BlockPos
        bastions = [] of Nav::BlockPos

        min_y = Math.max(world.min_y, center.y - radius)
        max_y = Math.min(world.max_y, center.y + radius)

        scanned = 0
        ((center.x - radius)..(center.x + radius)).each do |x|
          (min_y..max_y).each do |y|
            ((center.z - radius)..(center.z + radius)).each do |z|
              scanned += 1
              Fiber.yield if (scanned & 255) == 0
              blk = world.block_name(x, y, z).try(&.lchop("minecraft:"))
              next unless blk
              case blk
              when "nether_bricks"
                bricks << Nav::BlockPos.new(x, y, z)
              when "spawner"
                spawners << Nav::BlockPos.new(x, y, z)
              when "polished_blackstone_bricks", "gilded_blackstone"
                bastions << Nav::BlockPos.new(x, y, z)
              end
            end
          end
        end

        fortress_pos = bricks.min_by? { |p| p.euclid(center) }
        bastion_pos = bastions.min_by? { |p| p.euclid(center) }
        spawner_pos = spawners.select do |sp|
          bricks.any? { |bp| sp.euclid(bp) <= 16.0 }
        end.min_by? { |p| p.euclid(center) }

        ScanResult.new(
          fortress_pos: fortress_pos,
          spawner_pos: spawner_pos,
          bastion_pos: bastion_pos,
        )
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.scan_fortress(
          bot,
          memory : Brain::Memory? = nil,
          radius : Int32 = 96,
        ) : ScanResult
          dim = bot.world.name
          bricks = bot.find_blocks("nether_bricks", radius: radius, limit: 16)
          Fiber.yield
          spawners = bot.find_blocks("spawner", radius: radius, limit: 8)
          Fiber.yield
          bastion_hits = bot.find_blocks("polished_blackstone_bricks", radius: radius, limit: 4)
          Fiber.yield
          bastion_hits += bot.find_blocks("gilded_blackstone", radius: radius, limit: 4)
          Fiber.yield

          fortress_pos = bricks.first?.try { |s| Nav::BlockPos.new(s.position.x, s.position.y, s.position.z) }
          bastion_pos = bastion_hits.first?.try { |s| Nav::BlockPos.new(s.position.x, s.position.y, s.position.z) }
          spawner_pos = nil.as(Nav::BlockPos?)

          spawners.each do |sp|
            near_bricks = bot.find_blocks("nether_bricks", radius: 16, center: sp.position, limit: 1)
            Fiber.yield
            unless near_bricks.empty?
              spawner_pos = Nav::BlockPos.new(sp.position.x, sp.position.y, sp.position.z)
              break
            end
          end

          if memory
            memory.set("fortress", dim, fortress_pos.x, fortress_pos.y, fortress_pos.z) if fortress_pos
            memory.set("spawner", dim, spawner_pos.x, spawner_pos.y, spawner_pos.z) if spawner_pos
            memory.set("bastion", dim, bastion_pos.x, bastion_pos.y, bastion_pos.z) if bastion_pos && !memory.has?("bastion")
          end

          ScanResult.new(fortress_pos: fortress_pos, spawner_pos: spawner_pos, bastion_pos: bastion_pos)
        end

        def self.travel(
          bot,
          direction : String,
          distance : Int32 = 64,
          mode : String = "tunnel",
          memory : Brain::Memory? = nil,
          trace : Telemetry::Trace? = nil,
          max_time_s : Int32 = 180,
        ) : ToolExecution
          deadline = Time.instant + max_time_s.seconds
          dx, dz = direction_delta(direction)
          profile = Nav::Hazards.profile("the_nether")
          world = Nav::RosegoldWorldView.new(bot)

          start_vec = bot.location.block
          start_pos = Nav::BlockPos.new(start_vec.x, start_vec.y, start_vec.z)
          target_y = clamp_tunnel_y(start_pos.y)
          steps_taken = 0
          markers = 0
          lava_shifted = 0
          found_fortress = false
          found_spawner = false

          while bot.connected? && !bot.dead? && steps_taken < distance && Time.instant < deadline
            Safety.check_and_react(bot, trace)
            break unless bot.connected? && !bot.dead?

            # Avoid walking straight into a recorded bastion.
            if memory && (bwp = memory.get("bastion"))
              feet_now = bot.location.block
              bpos = Nav::BlockPos.new(bwp.x, bwp.y, bwp.z)
              if bpos.euclid(Nav::BlockPos.new(feet_now.x, feet_now.y, feet_now.z)) <= 12.0
                direction = rotate_clockwise(direction)
                dx, dz = direction_delta(direction)
              end
            end

            if mode == "surface"
              leg = Math.min(16, distance - steps_taken)
              cur_vec = bot.location.block
              goal = Nav::BlockPos.new(cur_vec.x + dx * leg, clamp_tunnel_y(cur_vec.y), cur_vec.z + dz * leg)
              opts = Nav::PathOptions.new(
                allow_dig: true,
                allow_bridge: true,
                allow_pillar: true,
                max_nodes: 3000,
                max_radius: 48,
                goal_tolerance: 2,
                hazard_profile: profile,
              )
              break unless Nav::Executor.navigate_to(bot, goal, trace, opts)
              steps_taken += leg
            else
              feet_vec = bot.location.block
              feet = Nav::BlockPos.new(feet_vec.x, clamp_tunnel_y(feet_vec.y), feet_vec.z)
              next_pos = feet.plus(dx, 0, dz)
              next_pos = Nav::BlockPos.new(next_pos.x, feet_vec.y, next_pos.z) if (feet_vec.y - target_y).abs <= 2

              lava_hits = tunnel_peek_lava(world, next_pos)
              unless lava_hits.empty?
                plug_positions(bot, lava_hits)
                # Shift 2 blocks sideways and continue.
                side_x = -dz
                side_z = dx
                shift = Nav::BlockPos.new(feet_vec.x + side_x * 2, feet_vec.y, feet_vec.z + side_z * 2)
                opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: true, allow_pillar: false, goal_tolerance: 1, hazard_profile: profile)
                Nav::Executor.navigate_to(bot, shift, trace, opts)
                lava_shifted += 1
                next
              end

              if world.passable?(next_pos) && world.passable?(next_pos.plus(0, -1, 0))
                # Cavern ahead: switch to surface A* with cobblestone bridging for a short stretch.
                leg = Math.min(16, distance - steps_taken)
                goal = Nav::BlockPos.new(feet_vec.x + dx * leg, feet_vec.y, feet_vec.z + dz * leg)
                opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: true, allow_pillar: true, max_nodes: 2500, goal_tolerance: 2, hazard_profile: profile)
                break unless Nav::Executor.navigate_to(bot, goal, trace, opts)
                steps_taken += leg
              else
                # Dig 1x2 tunnel step forward.
                head = next_pos.plus(0, 1, 0)
                floor = next_pos.plus(0, -1, 0)
                place_cobble_if_needed(bot, floor)
                dig_confirmed(bot, next_pos)
                dig_confirmed(bot, head)
                begin
                  bot.move_to(Rosegold::Vec3d.new(next_pos.x + 0.5, next_pos.y.to_f64, next_pos.z + 0.5), stuck_timeout_ticks: 25)
                rescue Rosegold::Physics::MovementStuck
                  break
                end
                steps_taken += 1
              end
            end

            # Scan for fortress every 16 blocks.
            if steps_taken > 0 && steps_taken % 16 == 0
              scan = scan_fortress(bot, memory: memory, radius: 96)
              if scan.fortress_pos
                found_fortress = true
                found_spawner = !scan.spawner_pos.nil?
                break
              end
            end

            # Drop cobblestone marker every 32 blocks for return tracking.
            if steps_taken > 0 && steps_taken % 32 == 0
              markers += 1
              cur = bot.location.block
              place_cobble_if_needed(bot, Nav::BlockPos.new(cur.x, cur.y - 1, cur.z))
              trace.try &.log("nether_marker", {
                direction: direction,
                steps:     steps_taken,
                pos:       {x: cur.x, y: cur.y, z: cur.z},
              })
            end
          end

          # Final scan after completing leg.
          if bot.connected? && !bot.dead? && !found_fortress
            scan = scan_fortress(bot, memory: memory, radius: 96)
            found_fortress = !scan.fortress_pos.nil?
            found_spawner = !scan.spawner_pos.nil?
          end

          ok = found_fortress || steps_taken >= Math.min(distance, 16)
          details = {
            "direction"      => JSON::Any.new(direction),
            "mode"           => JSON::Any.new(mode),
            "distance"       => JSON::Any.new(distance.to_i64),
            "steps_taken"    => JSON::Any.new(steps_taken.to_i64),
            "markers"        => JSON::Any.new(markers.to_i64),
            "lava_shifted"   => JSON::Any.new(lava_shifted.to_i64),
            "found_fortress" => JSON::Any.new(found_fortress),
            "found_spawner"  => JSON::Any.new(found_spawner),
          }
          summary = if found_fortress
                      "Found nether fortress after #{steps_taken} blocks #{direction} (spawner=#{found_spawner})"
                    else
                      "Traveled #{steps_taken}/#{distance} blocks #{direction} (#{mode}, fortress_not_found)"
                    end
          ToolExecution.new(ok, summary, details)
        end

        def self.retreat(
          bot,
          to : String,
          memory : Brain::Memory? = nil,
          trace : Telemetry::Trace? = nil,
          max_time_s : Int32 = 90,
        ) : ToolExecution
          target = to.downcase
          deadline = Time.instant + max_time_s.seconds
          profile = Nav::Hazards.profile(bot.world.name)

          case target
          when "cover"
            world = Nav::RosegoldWorldView.new(bot)
            feet_vec = bot.location.block
            feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
            if Build.enclosed_shelter?(world, feet)
              return ToolExecution.new(true, "Already in cover at #{feet}", {
                "to" => JSON::Any.new("cover"),
              })
            end

            dug = false
            [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].each do |dx, dz|
              wall = feet.plus(dx, 0, dz)
              next unless world.solid?(wall) && Nav::Hazards.safe_to_dig?(world, wall)
              (1..3).each do |dist|
                break if !bot.connected? || bot.dead? || Time.instant >= deadline
                col = feet.plus(dx * dist, 0, dz * dist)
                head = col.plus(0, 1, 0)
                floor = col.plus(0, -1, 0)
                break unless world.solid?(floor) && !Nav::Hazards.hazard?(world.block_name(floor))
                dig_confirmed(bot, col)
                dig_confirmed(bot, head)
                begin
                  bot.move_to(Rosegold::Vec3d.new(col.x + 0.5, col.y.to_f64, col.z + 0.5), stuck_timeout_ticks: 20)
                rescue Rosegold::Physics::MovementStuck
                  break
                end
              end
              seal = feet.plus(dx, 0, dz)
              place_cobble_if_needed(bot, seal)
              place_cobble_if_needed(bot, seal.plus(0, 1, 0))
              dug = true
              break
            end

            if dug
              return ToolExecution.new(true, "Retreated into sealed cover", {"to" => JSON::Any.new("cover")})
            end
            exec = Build.build_shelter(bot, trace)
            ToolExecution.new(exec.ok, "Retreat cover: #{exec.summary}", {"to" => JSON::Any.new("cover")})
          when "portal", "fortress"
            wp_name = target == "portal" ? (memory.try(&.has?("nether_portal")) ? "nether_portal" : "home_portal") : "fortress"
            wp = memory.try(&.get(wp_name))
            unless wp
              return ToolExecution.new(false, "No saved waypoint '#{wp_name}' for retreat", {
                "to" => JSON::Any.new(target),
              })
            end

            goal = Nav::BlockPos.new(wp.x, wp.y, wp.z)
            reached = false
            while bot.connected? && !bot.dead? && Time.instant < deadline
              feet_vec = bot.location.block
              cur = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
              if cur.euclid(goal) <= 3.0
                reached = true
                break
              end
              dist = cur.euclid(goal)
              step_dist = Math.min(32.0, dist)
              ratio = step_dist / dist
              mid = Nav::BlockPos.new(
                (cur.x + (goal.x - cur.x) * ratio).round.to_i32,
                (cur.y + (goal.y - cur.y) * ratio).round.to_i32,
                (cur.z + (goal.z - cur.z) * ratio).round.to_i32,
              )
              opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: true, allow_pillar: true, max_nodes: 3000, max_radius: 48, goal_tolerance: 2, hazard_profile: profile)
              break unless Nav::Executor.navigate_to(bot, mid, trace, opts)
            end

            ToolExecution.new(reached, reached ? "Retreated to #{wp_name} at #{goal}" : "Failed to reach #{wp_name} at #{goal}", {
              "to"       => JSON::Any.new(target),
              "waypoint" => JSON::Any.new(wp_name),
            })
          else
            ToolExecution.new(false, "Unknown retreat target '#{to}'")
          end
        end

        private def self.plug_positions(bot, positions : Array(Nav::BlockPos)) : Nil
          positions.each do |pos|
            place_cobble_if_needed(bot, pos)
          end
        end

        private def self.place_cobble_if_needed(bot, target : Nav::BlockPos) : Bool
          vec = Rosegold::Vec3i.new(target.x, target.y, target.z)
          cur = bot.block_at(vec)
          return true if cur && !Nav::WorldView.non_solid_block?(cur.name) && !Nav::Hazards.hazard?(cur.name)
          return false unless InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
          support = Nav::Executor.find_placement_support(bot, target)
          return false unless support
          against, face = support
          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.place_block_against(against, face)
          bot.wait_ticks(2) if bot.connected?
          chk = bot.block_at(vec)
          !!(chk && !Nav::WorldView.non_solid_block?(chk.name))
        end

        private def self.dig_confirmed(bot, target : Nav::BlockPos) : Bool
          vec = Rosegold::Vec3i.new(target.x, target.y, target.z)
          blk = bot.block_at(vec)
          return true if blk.nil? || Nav::WorldView.non_solid_block?(blk.name)
          InventoryMgr.equip_best_tool(bot, blk.name)
          bot.look_at(vec.centered_3d)
          est = begin
            bot.estimated_break_ticks(blk.name)
          rescue
            40
          end
          broken = false
          begin
            bot.start_digging
            (est + 15).times do
              break unless bot.connected?
              bot.wait_tick
              chk = bot.block_at(vec)
              if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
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
      {% end %}
    end
  end
end
