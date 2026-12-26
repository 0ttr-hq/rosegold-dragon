require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "../brain/memory"
require "./safety"

module RosegoldDragon
  module Skills
    module Fluids
      SHORE_STAND_OFFSETS = [
        # Distance-1 cardinal shore stands (same level)
        {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
        # Diagonal shore stands (same level)
        {1, 0, 1}, {-1, 0, 1}, {1, 0, -1}, {-1, 0, -1},
        # Distance-1 cardinal shore stands (one block above)
        {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
        # Diagonal shore stands (one block above)
        {1, 1, 1}, {-1, 1, 1}, {1, 1, -1}, {-1, 1, -1},
        # Distance-2 cardinal stands (same level, then one block above)
        {2, 0, 0}, {-2, 0, 0}, {0, 0, 2}, {0, 0, -2},
        {2, 1, 0}, {-2, 1, 0}, {0, 1, 2}, {0, 1, -2},
        # Distance-3 cardinal stands (same level)
        {3, 0, 0}, {-3, 0, 0}, {0, 0, 3}, {0, 0, -3},
      ]

      def self.source_block?(
        name : String,
        properties : Hash(String, String),
        expected_fluid : String,
      ) : Bool
        clean_name = name.lchop("minecraft:")
        clean_expected = expected_fluid.lchop("minecraft:")
        return false unless clean_name == clean_expected
        properties["level"]? == "0"
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.find_source_blocks(bot, fluid : String, radius : Int32 = 48, limit : Int32 = 32) : Array(Rosegold::Vec3i)
          clean = fluid.lchop("minecraft:")
          hits = bot.find_blocks(clean, radius: radius, limit: limit)
          sources = [] of Rosegold::Vec3i
          hits.each do |snap|
            if source_block?(snap.name, snap.properties, clean)
              sources << snap.position
            end
          end
          sources
        end

        def self.collect(
          bot,
          fluid : String,
          trace : Telemetry::Trace? = nil,
          memory : Brain::Memory? = nil,
          max_radius : Int32 = 48,
          max_time_s : Int32 = 60,
        ) : ToolExecution
          clean = fluid.lchop("minecraft:").downcase
          filled_item = "#{clean}_bucket"
          deadline = Time.instant + max_time_s.seconds

          if bot.inventory.count("bucket") <= 0
            return ToolExecution.new(false, "Cannot collect #{clean}: no empty bucket in inventory", {
              "fluid" => JSON::Any.new(clean),
            })
          end

          sources = find_source_blocks(bot, clean, radius: max_radius, limit: 32)
          if sources.empty? && clean == "lava" && memory
            if wp = memory.get("lava_pool")
              if wp.dimension == bot.world.name.lchop("minecraft:")
                goal = Nav::BlockPos.new(wp.x, wp.y, wp.z)
                opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: false, goal_tolerance: 3)
                Nav::Executor.navigate_to(bot, goal, trace, opts)
                sources = find_source_blocks(bot, clean, radius: 16, limit: 16)
              end
            end
          end

          if sources.empty?
            return ToolExecution.new(false, "No #{clean} source block found within #{max_radius} blocks", {
              "fluid" => JSON::Any.new(clean),
            })
          end

          if clean == "lava" && memory
            first = sources.first
            memory.set("lava_pool", bot.world.name, first.x, first.y, first.z)
          end

          attempts = 0
          block_changed = false
          inv_changed = false
          target_pos = sources.first

          sources.first(3).each do |src|
            break if attempts >= 3 || !bot.connected? || bot.dead? || Time.instant >= deadline
            target_pos = src
            stands = stand_positions_around(bot, src)

            if stands.empty?
              attempts += 1
              Safety.check_and_react(bot, trace)
              break unless bot.connected? && !bot.dead?

              goal = Nav::BlockPos.new(src.x, src.y, src.z)
              opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: false, goal_tolerance: 3)
              Nav::Executor.navigate_to(bot, goal, trace, opts)

              attempted, cur_inv, cur_blk, ok_result = try_collect_from_source(bot, src, clean, filled_item, attempts)
              if attempted
                inv_changed = cur_inv
                block_changed = cur_blk
              end
              return ok_result if ok_result
              next
            end

            stands.first(3).each do |stand|
              break if attempts >= 3 || !bot.connected? || bot.dead? || Time.instant >= deadline
              attempts += 1
              Safety.check_and_react(bot, trace)
              break unless bot.connected? && !bot.dead?

              goal = Nav::BlockPos.new(stand.x, stand.y, stand.z)
              opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 1)
              Nav::Executor.navigate_to(bot, goal, trace, opts)

              attempted, cur_inv, cur_blk, ok_result = try_collect_from_source(bot, src, clean, filled_item, attempts)
              if attempted
                inv_changed = cur_inv
                block_changed = cur_blk
              end
              return ok_result if ok_result
            end
          end

          details = {
            "fluid"         => JSON::Any.new(clean),
            "attempts"      => JSON::Any.new(attempts.to_i64),
            "inv_changed"   => JSON::Any.new(inv_changed),
            "block_changed" => JSON::Any.new(block_changed),
            "pos"           => JSON::Any.new({
              "x" => JSON::Any.new(target_pos.x.to_i64),
              "y" => JSON::Any.new(target_pos.y.to_i64),
              "z" => JSON::Any.new(target_pos.z.to_i64),
            }),
          }
          ToolExecution.new(false, "Failed to collect #{filled_item} after #{attempts} attempt(s) (inv_changed=#{inv_changed}, block_changed=#{block_changed})", details)
        end

        def self.place(
          bot,
          fluid : String,
          target : Nav::BlockPos,
          against : Rosegold::Vec3i,
          face : BlockFace,
          trace : Telemetry::Trace? = nil,
        ) : Bool
          clean = fluid.lchop("minecraft:").downcase
          filled_item = "#{clean}_bucket"
          target_vec = Rosegold::Vec3i.new(target.x, target.y, target.z)

          3.times do
            break unless bot.connected? && !bot.dead?
            Safety.check_and_react(bot, trace)
            return false if bot.inventory.count(filled_item) <= 0
            return false unless bot.inventory.pick(filled_item)

            filled_before = bot.inventory.count(filled_item)
            empty_before = bot.inventory.count("bucket")

            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.place_block_against(against, face)

            inv_ok = false
            6.times do
              break unless bot.connected?
              bot.wait_tick
              if bot.inventory.count(filled_item) < filled_before && bot.inventory.count("bucket") > empty_before
                inv_ok = true
                break
              end
            end

            blk_name = bot.block_at(target_vec).try(&.name.lchop("minecraft:"))
            block_ok = blk_name == clean || blk_name == "obsidian" || blk_name == "cobblestone" || blk_name == "stone"
            return true if inv_ok && block_ok
          end

          false
        end

        def self.pickup(
          bot,
          fluid : String,
          pos : Nav::BlockPos,
          trace : Telemetry::Trace? = nil,
        ) : Bool
          clean = fluid.lchop("minecraft:").downcase
          filled_item = "#{clean}_bucket"
          vec = Rosegold::Vec3i.new(pos.x, pos.y, pos.z)

          3.times do
            break unless bot.connected? && !bot.dead?
            Safety.check_and_react(bot, trace)
            return false if bot.inventory.count("bucket") <= 0
            return false unless bot.inventory.pick("bucket")

            empty_before = bot.inventory.count("bucket")
            filled_before = bot.inventory.count(filled_item)

            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.use_hand(vec.centered_3d, :main_hand)

            6.times do
              break unless bot.connected?
              bot.wait_tick
              if bot.inventory.count("bucket") < empty_before && bot.inventory.count(filled_item) > filled_before
                return true
              end
            end
          end

          false
        end

        private def self.try_collect_from_source(
          bot,
          src : Rosegold::Vec3i,
          clean : String,
          filled_item : String,
          attempts : Int32,
        ) : {Bool, Bool, Bool, ToolExecution?}
          return {false, false, false, nil} unless (src.centered_3d - bot.eyes).length <= 4.5
          return {false, false, false, nil} unless bot.inventory.pick("bucket")

          buckets_before = bot.inventory.count("bucket")
          filled_before = bot.inventory.count(filled_item)

          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.use_hand(src.centered_3d, :main_hand)

          inv_changed = false
          8.times do
            break unless bot.connected?
            bot.wait_tick
            if bot.inventory.count("bucket") < buckets_before && bot.inventory.count(filled_item) > filled_before
              inv_changed = true
              break
            end
          end

          block_changed = if snap = bot.block_at(src)
                            !source_block?(snap.name, snap.properties, clean)
                          else
                            true
                          end

          if inv_changed && (block_changed || clean == "water")
            details = {
              "fluid"         => JSON::Any.new(clean),
              "attempts"      => JSON::Any.new(attempts.to_i64),
              "inv_changed"   => JSON::Any.new(inv_changed),
              "block_changed" => JSON::Any.new(block_changed),
              "pos"           => JSON::Any.new({
                "x" => JSON::Any.new(src.x.to_i64),
                "y" => JSON::Any.new(src.y.to_i64),
                "z" => JSON::Any.new(src.z.to_i64),
              }),
            }
            return {true, inv_changed, block_changed, ToolExecution.new(true, "Collected #{filled_item} from (#{src.x}, #{src.y}, #{src.z}) in #{attempts} attempt(s)", details)}
          end

          {true, inv_changed, block_changed, nil}
        end

        private def self.stand_positions_around(bot, source : Rosegold::Vec3i) : Array(Rosegold::Vec3i)
          positions = [] of Rosegold::Vec3i
          SHORE_STAND_OFFSETS.each do |dx, dy, dz|
            cand = source.plus(dx, dy, dz)
            floor = bot.block_at(cand.down).try(&.name)
            feet = bot.block_at(cand).try(&.name)
            head = bot.block_at(cand.up).try(&.name)
            next unless floor && feet && head
            next if Nav::Hazards.hazard?(floor) || Nav::Hazards.hazard?(feet) || Nav::Hazards.hazard?(head)
            next if Nav::WorldView.non_solid_block?(floor)
            next unless Nav::WorldView.non_solid_block?(feet) && Nav::WorldView.non_solid_block?(head)
            positions << cand
          end
          bot_loc = bot.location
          positions.sort_by do |cand|
            dx = (cand.x + 0.5) - bot_loc.x
            dy = cand.y.to_f64 - bot_loc.y
            dz = (cand.z + 0.5) - bot_loc.z
            dx * dx + dy * dy + dz * dz
          end
        end
      {% end %}
    end
  end
end
