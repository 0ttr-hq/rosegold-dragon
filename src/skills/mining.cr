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
    module Mining
      struct PeekResult
        getter safe : Bool
        getter hazard_pos : Nav::BlockPos?
        getter hazard_block : String?

        def initialize(@safe : Bool, @hazard_pos : Nav::BlockPos? = nil, @hazard_block : String? = nil)
        end
      end

      FACE_OFFSETS = [
        {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}, {0, 1, 0}, {0, -1, 0},
      ]

      CARDINAL_XZ = [{1, 0}, {0, 1}, {-1, 0}, {0, -1}]

      def self.ore_blocks(ore : String, dimension : String = "overworld") : Array(String)
        clean = ore.lchop("minecraft:").downcase
        dim = dimension.lchop("minecraft:")
        case clean
        when "iron"
          ["iron_ore", "deepslate_iron_ore"]
        when "coal"
          ["coal_ore", "deepslate_coal_ore"]
        when "gold"
          dim == "the_nether" ? ["nether_gold_ore"] : ["gold_ore", "deepslate_gold_ore"]
        when "diamond"
          ["diamond_ore", "deepslate_diamond_ore"]
        when "lava_search"
          [] of String
        else
          ["#{clean}_ore"]
        end
      end

      def self.drop_item(ore : String, dimension : String = "overworld") : String
        clean = ore.lchop("minecraft:").downcase
        dim = dimension.lchop("minecraft:")
        case clean
        when "iron"        then "raw_iron"
        when "coal"        then "coal"
        when "gold"        then dim == "the_nether" ? "gold_nugget" : "raw_gold"
        when "diamond"     then "diamond"
        when "lava_search" then "lava_pool"
        else                    clean
        end
      end

      def self.target_y(ore : String, current_y : Int32, dimension : String = "overworld") : Int32
        clean = ore.lchop("minecraft:").downcase
        dim = dimension.lchop("minecraft:")
        case clean
        when "iron"        then 16
        when "diamond"     then -54
        when "gold"        then dim == "the_nether" ? 64 : -16
        when "coal"        then current_y >= 60 ? current_y : 96
        when "lava_search" then -50
        else                    16
        end
      end

      def self.required_pickaxe_tier(ore : String) : Array(String)
        case ore.lchop("minecraft:").downcase
        when "coal"
          ["wooden_pickaxe", "stone_pickaxe", "iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        when "iron"
          ["stone_pickaxe", "iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        when "gold", "diamond"
          ["iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        else
          ["stone_pickaxe", "iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        end
      end

      def self.has_required_pickaxe?(ore : String, inv : Hash(String, Int32)) : Bool
        required_pickaxe_tier(ore).any? { |pick| inv.fetch(pick, 0) > 0 }
      end

      def self.safe_collected_count(inv_before : Int32, inv_after : Int32) : Int32
        Math.max(0, inv_after - inv_before)
      end

      def self.lava_search_blocked_cycles_exceeded?(consecutive_blocked : Int32, blocks_dug : Int32) : Bool
        consecutive_blocked >= 8
      end

      def self.peek_dig(
        world : Nav::WorldView,
        target : Nav::BlockPos,
        check_water_above : Bool = true,
      ) : PeekResult
        blk = world.block_name(target)
        return PeekResult.new(false, target, blk) unless blk && Nav::Hazards.breakable?(blk)
        return PeekResult.new(false, target, "void") if Nav::Hazards.void?(world, target.y)

        FACE_OFFSETS.each do |dx, dy, dz|
          nb_pos = target.plus(dx, dy, dz)
          nb = world.block_name(nb_pos).try(&.lchop("minecraft:"))
          next unless nb
          if nb == "lava" || nb == "flowing_lava"
            return PeekResult.new(false, nb_pos, nb)
          end
          if check_water_above && Nav::WorldView.water_block?(nb)
            return PeekResult.new(false, nb_pos, nb)
          end
        end

        PeekResult.new(true)
      end

      def self.staircase_step_safe?(
        world : Nav::WorldView,
        feet : Nav::BlockPos,
        dx : Int32,
        dz : Int32,
      ) : Bool
        # Never dig straight down.
        return false if dx == 0 && dz == 0

        next_col = feet.plus(dx, -1, dz)
        floor = next_col.plus(0, -1, 0)
        return false if Nav::Hazards.void?(world, floor.y)
        floor_blk = world.block_name(floor)
        return false unless floor_blk && world.solid?(floor) && !Nav::Hazards.hazard?(floor_blk) && !world.water?(floor)
        return false if world.water?(feet.plus(dx, 2, dz))

        cells = [feet.plus(dx, 1, dz), feet.plus(dx, 0, dz), next_col]
        cells.all? do |cell|
          blk = world.block_name(cell)
          next false unless blk
          next false if Nav::Hazards.hazard?(blk) || world.water?(cell)
          world.passable?(cell) || peek_dig(world, cell).safe
        end
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.mine_ore(
          bot,
          ore : String,
          count : Int32,
          trace : Telemetry::Trace? = nil,
          memory : Brain::Memory? = nil,
          max_time_s : Int32 = 180,
          seal_entrance : Bool = false,
          stay_underground : Bool = false,
        ) : ToolExecution
          clean_ore = ore.lchop("minecraft:").downcase
          is_lava_search = clean_ore == "lava_search"
          dim = bot.world.name
          inv_start = InventoryMgr.snapshot_inventory(bot)
          unless has_required_pickaxe?(clean_ore, inv_start)
            return ToolExecution.new(false, "Missing required pickaxe tier for #{clean_ore} ore", {
              "ore" => JSON::Any.new(clean_ore),
            })
          end

          effective_memory = memory || Brain::Memory.new
          blocks = ore_blocks(clean_ore, dim)
          item_key = drop_item(clean_ore, dim)
          inv_before = is_lava_search ? 0 : bot.inventory.count(item_key)
          target_total = inv_before + count
          entry_vec = bot.location.block
          entry_pos = Nav::BlockPos.new(entry_vec.x, entry_vec.y, entry_vec.z)
          goal_y = target_y(clean_ore, entry_pos.y, dim)
          budget_s = is_lava_search ? Math.min(max_time_s, 120) : max_time_s
          deadline = Time.instant + budget_s.seconds
          dig_deadline = (is_lava_search && budget_s > 35) ? (deadline - 25.seconds) : deadline
          world = Nav::RosegoldWorldView.new(bot)

          blocks_dug = 0
          torches_placed = 0
          lava_plugged = 0
          water_plugged = 0
          dir_idx = 0
          tunnel_steps = 0
          staircase_steps = 0
          entrance_sealed = false
          last_dry_pos = entry_pos
          prev_bot_pos = entry_pos
          consecutive_blocked = 0
          blocked_abort = false
          flooded = false

          if is_lava_search
            record_nearby_lava(bot, effective_memory, radius: 24)
            if wp = effective_memory.get("lava_pool")
              wp_vec = Rosegold::Vec3i.new(wp.x, wp.y, wp.z)
              dist_to_lava = (wp_vec.centered_3d - bot.location).length
              if dist_to_lava <= 10.0
                return lava_search_found_result(wp, blocks_dug, torches_placed, lava_plugged, water_plugged, bot.location.block.y)
              end
              # Lava is known but far away: dig toward it instead of returning.
              goal_y = wp.y
            end
          end

          while bot.connected? && !bot.dead? && Time.instant < dig_deadline
            if is_lava_search
              if lava_search_blocked_cycles_exceeded?(consecutive_blocked, blocks_dug)
                blocked_abort = true
                break
              end
              if wp = effective_memory.get("lava_pool")
                wp_vec = Rosegold::Vec3i.new(wp.x, wp.y, wp.z)
                break if (wp_vec.centered_3d - bot.location).length <= 10.0
              end
            else
              break if bot.inventory.count(item_key) >= target_total
            end

            if bot_in_water?(bot, world)
              flooded = true
              recover_from_flood(bot, world, last_dry_pos, trace)
              break
            end

            feet_now_vec = bot.location.block
            cur_feet = Nav::BlockPos.new(feet_now_vec.x, feet_now_vec.y, feet_now_vec.z)
            if cur_feet != prev_bot_pos
              consecutive_blocked = 0
              prev_bot_pos = cur_feet
            end
            last_dry_pos = cur_feet

            Safety.check_and_react(bot, trace)
            break unless bot.connected? && !bot.dead?
            if bot_in_water?(bot, world)
              flooded = true
              recover_from_flood(bot, world, last_dry_pos, trace)
              break
            end

            record_nearby_lava(bot, effective_memory, radius: 24)
            if is_lava_search
              if lp = effective_memory.get("lava_pool")
                lp_vec = Rosegold::Vec3i.new(lp.x, lp.y, lp.z)
                break if (lp_vec.centered_3d - bot.location).length <= 10.0
              end
            end

            # 1. Always mine visible ore first (skipped for lava_search).
            unless is_lava_search
              visible = find_ores(bot, blocks, radius: 24)
              unless visible.empty?
                target_snap = visible.first
                if mine_ore_block(bot, world, target_snap.position, target_snap.name, item_key, target_total, trace, deadline: dig_deadline)
                  blocks_dug += 1
                  consecutive_blocked = 0
                  torches_placed += maybe_place_torch(bot, blocks_dug)
                  if bot_in_water?(bot, world)
                    flooded = true
                    recover_from_flood(bot, world, last_dry_pos, trace)
                    break
                  end
                  next
                else
                  plugged_kind = try_plug_adjacent_hazard(bot, world, target_snap.position)
                  if plugged_kind == :lava
                    lava_plugged += 1
                  elsif plugged_kind == :water
                    water_plugged += 1
                  end
                end
              end
            end

            # 2. Dig 1x2 staircase toward the ore's best Y.
            feet_vec = bot.location.block
            feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
            dx, dz = CARDINAL_XZ[dir_idx % 4]

            if feet.y > goal_y + 2 && dim.lchop("minecraft:") == "overworld"
              if staircase_step_safe?(world, feet, dx, dz)
                cells = [feet.plus(dx, 1, dz), feet.plus(dx, 0, dz), feet.plus(dx, -1, dz)]
                dug_ok = true
                cells.each do |c|
                  break if Time.instant >= dig_deadline
                  next if world.passable?(c)
                  peek = peek_dig(world, c)
                  unless peek.safe
                    if peek_is_water?(peek)
                      water_plugged += 1 if plug_hazard(bot, peek)
                    else
                      lava_plugged += 1 if plug_hazard(bot, peek)
                      record_nearby_lava(bot, effective_memory, radius: 24) if is_lava_search
                    end
                    dir_idx += 1
                    consecutive_blocked += 1 if is_lava_search
                    dug_ok = false
                    break
                  end
                  if mine_single_confirmed(bot, c)
                    blocks_dug += 1
                    consecutive_blocked = 0
                    torches_placed += maybe_place_torch(bot, blocks_dug)
                    if is_lava_search && blocks_dug % 4 == 0
                      record_nearby_lava(bot, effective_memory, radius: 24)
                      if lava_pool_within_range?(bot, effective_memory, 10.0)
                        dug_ok = false
                        break
                      end
                    end
                    if bot_in_water?(bot, world)
                      flooded = true
                      recover_from_flood(bot, world, last_dry_pos, trace)
                      dug_ok = false
                      break
                    end
                  else
                    dir_idx += 1
                    consecutive_blocked += 1 if is_lava_search
                    dug_ok = false
                    break
                  end
                end
                break if flooded || Time.instant >= dig_deadline || (is_lava_search && lava_pool_within_range?(bot, effective_memory, 10.0))
                if dug_ok
                  step_dest = feet.plus(dx, -1, dz)
                  move_dur = Nav::Executor.step_max_duration(dig_deadline, 6.seconds)
                  if move_dur > Time::Span.zero &&
                     Nav::Executor.bounded_move_to(
                       bot,
                       Rosegold::Vec3d.new(step_dest.x + 0.5, step_dest.y.to_f64, step_dest.z + 0.5),
                       stuck_timeout_ticks: 25,
                       max_duration: move_dur,
                     )
                    staircase_steps += 1
                    consecutive_blocked = 0
                    if bot_in_water?(bot, world)
                      flooded = true
                      recover_from_flood(bot, world, last_dry_pos, trace)
                      break
                    end
                    last_dry_pos = step_dest
                    prev_bot_pos = step_dest
                    if seal_entrance && !entrance_sealed && staircase_steps == 2
                      Build.seal_staircase_behind(bot, step_dest, dx, dz)
                      entrance_sealed = true
                    end
                  else
                    dir_idx += 1
                    consecutive_blocked += 1 if is_lava_search
                  end
                end
                next
              end
            end

            # 3. 1x2 branch tunnel with side checks every 3 blocks.
            next_col = feet.plus(dx, 0, dz)
            head = next_col.plus(0, 1, 0)
            floor = next_col.plus(0, -1, 0)

            unless world.solid?(floor) && !Nav::Hazards.hazard?(world.block_name(floor)) && !world.water?(floor)
              dir_idx += 1
              consecutive_blocked += 1 if is_lava_search
              next
            end

            if world.water?(next_col) || world.water?(head) || world.water?(head.plus(0, 1, 0))
              [head.plus(0, 1, 0), head, next_col].each do |wpos|
                if world.water?(wpos)
                  water_plugged += 1 if plug_hazard(bot, PeekResult.new(false, wpos, world.block_name(wpos)))
                end
              end
              dir_idx += 1
              consecutive_blocked += 1 if is_lava_search
              next
            end

            peek_feet = peek_dig(world, next_col)
            peek_head = peek_dig(world, head)
            if (!world.passable?(next_col) && !peek_feet.safe) || (!world.passable?(head) && !peek_head.safe)
              bad_peek = peek_feet.safe ? peek_head : peek_feet
              if peek_is_water?(bad_peek)
                water_plugged += 1 if plug_hazard(bot, bad_peek)
              else
                lava_plugged += 1 if plug_hazard(bot, bad_peek)
                record_nearby_lava(bot, effective_memory, radius: 24) if is_lava_search
              end
              dir_idx += 1
              consecutive_blocked += 1 if is_lava_search
              next
            end

            dug_step = true
            [next_col, head].each do |c|
              break if Time.instant >= dig_deadline
              next if world.passable?(c)
              if mine_single_confirmed(bot, c)
                blocks_dug += 1
                consecutive_blocked = 0
                torches_placed += maybe_place_torch(bot, blocks_dug)
                if is_lava_search && blocks_dug % 4 == 0
                  record_nearby_lava(bot, effective_memory, radius: 24)
                  if lava_pool_within_range?(bot, effective_memory, 10.0)
                    dug_step = false
                    break
                  end
                end
                if bot_in_water?(bot, world)
                  flooded = true
                  recover_from_flood(bot, world, last_dry_pos, trace)
                  dug_step = false
                  break
                end
              else
                dug_step = false
                break
              end
            end
            break if flooded || Time.instant >= dig_deadline || (is_lava_search && lava_pool_within_range?(bot, effective_memory, 10.0))
            break unless dug_step

            move_dur = Nav::Executor.step_max_duration(dig_deadline, 6.seconds)
            if move_dur > Time::Span.zero &&
               Nav::Executor.bounded_move_to(
                 bot,
                 Rosegold::Vec3d.new(next_col.x + 0.5, next_col.y.to_f64, next_col.z + 0.5),
                 stuck_timeout_ticks: 25,
                 max_duration: move_dur,
               )
              consecutive_blocked = 0
              if bot_in_water?(bot, world)
                flooded = true
                recover_from_flood(bot, world, last_dry_pos, trace)
                break
              end
              last_dry_pos = next_col
              prev_bot_pos = next_col
            else
              dir_idx += 1
              consecutive_blocked += 1 if is_lava_search
              next
            end

            tunnel_steps += 1
            if !is_lava_search && tunnel_steps % 3 == 0
              # Side check for adjacent ore blocks in the wall.
              side_ores = find_ores(bot, blocks, radius: 5)
              side_ores.each do |snap|
                break if bot.inventory.count(item_key) >= target_total || Time.instant >= dig_deadline
                if mine_ore_block(bot, world, snap.position, snap.name, item_key, target_total, trace, deadline: dig_deadline)
                  blocks_dug += 1
                  consecutive_blocked = 0
                  if bot_in_water?(bot, world)
                    flooded = true
                    recover_from_flood(bot, world, last_dry_pos, trace)
                    break
                  end
                end
              end
              break if flooded
            end
          end

          if is_lava_search
            record_nearby_lava(bot, effective_memory, radius: 24) if bot.connected? && !bot.dead?
            if wp = effective_memory.get("lava_pool")
              wp_vec = Rosegold::Vec3i.new(wp.x, wp.y, wp.z)
              dist_to_lava = (wp_vec.centered_3d - bot.location).length
              if dist_to_lava <= 10.0
                return lava_search_found_result(wp, blocks_dug, torches_placed, lava_plugged, water_plugged, bot.location.block.y)
              end
              # Staircase couldn't reach lava (probably blocked by water).
              # Try multi-leg approach as fallback within the overall deadline.
              if bot.connected? && !bot.dead? && !flooded && !blocked_abort && Time.instant < deadline
                approach_res = Skills::Fluids.approach_source(bot, wp_vec, deadline, trace)
                if approach_res == :ok || (wp_vec.centered_3d - bot.location).length <= 10.0
                  return lava_search_found_result(wp, blocks_dug, torches_placed, lava_plugged, water_plugged, bot.location.block.y)
                end
              end
            end

            returned = false
            if bot.connected? && !bot.dead? && !stay_underground && !flooded && Time.instant < deadline
              cap = Time.instant + 25.seconds
              ret_deadline = deadline < cap ? deadline : cap
              opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: true, max_nodes: 2500, goal_tolerance: 2)
              returned = Nav::Executor.navigate_to(bot, entry_pos, trace, opts, deadline: ret_deadline)
            end

            died = bot.dead?
            details = {
              "ore"               => JSON::Any.new(clean_ore),
              "found_lava"        => JSON::Any.new(false),
              "blocks_dug"        => JSON::Any.new(blocks_dug.to_i64),
              "torches_placed"    => JSON::Any.new(torches_placed.to_i64),
              "lava_plugged"      => JSON::Any.new(lava_plugged.to_i64),
              "water_plugged"     => JSON::Any.new(water_plugged.to_i64),
              "flooded"           => JSON::Any.new(flooded),
              "died"              => JSON::Any.new(died),
              "returned_to_entry" => JSON::Any.new(returned),
              "final_y"           => JSON::Any.new(bot.location.block.y.to_i64),
              "blocked_abort"     => JSON::Any.new(blocked_abort),
            }
            if blocked_abort
              details["reason"] = JSON::Any.new("blocked_by_water_or_terrain")
            end
            summary = if blocked_abort
                        "Lava search aborted (reason=blocked_by_water_or_terrain) at y=#{bot.location.block.y} (blocks_dug=#{blocks_dug}, lava_plugged=#{lava_plugged}, water_plugged=#{water_plugged}, returned=#{returned})"
                      else
                        "Lava search found no lava pool down to y=#{bot.location.block.y} (blocks_dug=#{blocks_dug}, lava_plugged=#{lava_plugged}, water_plugged=#{water_plugged}, returned=#{returned})"
                      end
            return ToolExecution.new(false, summary, details)
          end

          # Return toward entry column unless asked to stay underground or flooded.
          returned = false
          if bot.connected? && !bot.dead? && !stay_underground && !flooded
            ret_deadline = Time.instant + 25.seconds
            opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: true, max_nodes: 2500, goal_tolerance: 2)
            returned = Nav::Executor.navigate_to(bot, entry_pos, trace, opts, deadline: ret_deadline)
          end

          inv_after = bot.inventory.count(item_key)
          collected = safe_collected_count(inv_before, inv_after)
          died = bot.dead?
          ok = !flooded && !died && collected >= count

          details = {
            "ore"               => JSON::Any.new(clean_ore),
            "item"              => JSON::Any.new(item_key),
            "requested"         => JSON::Any.new(count.to_i64),
            "collected"         => JSON::Any.new(collected.to_i64),
            "inventory_after"   => JSON::Any.new(inv_after.to_i64),
            "blocks_dug"        => JSON::Any.new(blocks_dug.to_i64),
            "torches_placed"    => JSON::Any.new(torches_placed.to_i64),
            "lava_plugged"      => JSON::Any.new(lava_plugged.to_i64),
            "water_plugged"     => JSON::Any.new(water_plugged.to_i64),
            "flooded"           => JSON::Any.new(flooded),
            "died"              => JSON::Any.new(died),
            "returned_to_entry" => JSON::Any.new(returned),
          }
          summary = if died
                      "Mined #{collected}/#{count} #{item_key} (died during call, blocks_dug=#{blocks_dug}, lava_plugged=#{lava_plugged}, water_plugged=#{water_plugged}, returned=#{returned})"
                    elsif flooded
                      "Mined #{collected}/#{count} #{item_key} (flooded, blocks_dug=#{blocks_dug}, lava_plugged=#{lava_plugged}, water_plugged=#{water_plugged}, returned=#{returned})"
                    else
                      "Mined #{collected}/#{count} #{item_key} (blocks_dug=#{blocks_dug}, lava_plugged=#{lava_plugged}, water_plugged=#{water_plugged}, returned=#{returned})"
                    end
          ToolExecution.new(ok, summary, details)
        end

        private def self.find_ores(bot, names : Array(String), radius : Int32) : Array(Rosegold::Bot::BlockSnapshot)
          results = [] of Rosegold::Bot::BlockSnapshot
          names.each do |bname|
            bot.find_blocks(bname, radius: radius, limit: 12).each do |snap|
              results << snap
            end
            Fiber.yield
          end
          loc = bot.location
          results.sort_by! do |snap|
            dx = (snap.position.x + 0.5) - loc.x
            dy = (snap.position.y + 0.5) - loc.y
            dz = (snap.position.z + 0.5) - loc.z
            dx * dx + dy * dy + dz * dz
          end
          results
        end

        private def self.mine_ore_block(
          bot,
          world : Nav::WorldView,
          target : Rosegold::Vec3i,
          expected_name : String,
          item_key : String,
          target_total : Int32,
          trace : Telemetry::Trace?,
          deadline : Time::Instant? = nil,
        ) : Bool
          pos = Nav::BlockPos.new(target.x, target.y, target.z)
          return false unless peek_dig(world, pos).safe

          if (target.centered_3d - bot.eyes).length > 4.2
            opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: false, max_nodes: 2000, goal_tolerance: 2)
            Nav::Executor.navigate_to(bot, pos, trace, opts, deadline: deadline)
          end
          return false if (target.centered_3d - bot.eyes).length > 4.5

          InventoryMgr.equip_best_tool(bot, expected_name)
          return false unless mine_single_confirmed(bot, pos)

          collect_drops_near(bot, target, item_key, target_total)
          true
        end

        private def self.mine_single_confirmed(bot, pos : Nav::BlockPos) : Bool
          vec = Rosegold::Vec3i.new(pos.x, pos.y, pos.z)
          blk = bot.block_at(vec)
          return true if blk.nil? || Nav::WorldView.non_solid_block?(blk.name)

          InventoryMgr.equip_best_tool(bot, blk.name)
          bot.look_at(vec.centered_3d)
          est = begin
            bot.estimated_break_ticks(blk.name)
          rescue
            80
          end
          broken = false
          begin
            bot.start_digging
            (est + 25).times do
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

        private def self.collect_drops_near(bot, target : Rosegold::Vec3i, item_key : String, target_total : Int32) : Nil
          12.times do
            break unless bot.connected?
            break if bot.inventory.count(item_key) >= target_total
            if item_ent = bot.nearest_entity(max_distance: 5.0) { |e| e.type == "item" }
              unless Nav::Executor.bounded_move_to(
                       bot,
                       item_ent.position.with_y(bot.location.y),
                       stuck_timeout_ticks: 15,
                       max_duration: 3.seconds,
                     )
                bot.wait_tick if bot.connected?
              end
            else
              bot.wait_tick
            end
          end
        end

        private def self.maybe_place_torch(bot, blocks_dug : Int32) : Int32
          return 0 unless blocks_dug > 0 && blocks_dug % 8 == 0
          return 0 if bot.inventory.count("torch") <= 0
          return 0 unless bot.inventory.pick("torch")

          feet = bot.location.block
          below = feet.down
          return 0 unless bot.block_at(below).try { |b| !Nav::WorldView.non_solid_block?(b.name) }
          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.place_block_against(below, BlockFace::Top)
          bot.wait_ticks(2) if bot.connected?
          chk = bot.block_at(feet).try(&.name.lchop("minecraft:"))
          (chk == "torch" || chk == "wall_torch") ? 1 : 0
        end

        private def self.peek_is_water?(peek : PeekResult) : Bool
          hb = peek.hazard_block
          !hb.nil? && Nav::WorldView.water_block?(hb)
        end

        private def self.bot_in_water?(bot, world : Nav::WorldView) : Bool
          return false unless bot.connected?
          feet_vec = bot.location.block
          feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
          world.water?(feet) || world.water?(feet.plus(0, 1, 0)) || bot.world.eye_in_water?(bot.eyes)
        end

        private def self.recover_from_flood(
          bot,
          world : Nav::WorldView,
          last_dry_pos : Nav::BlockPos,
          trace : Telemetry::Trace?,
        ) : Nil
          Safety.check_and_react(bot, trace)
          return unless bot.connected? && !bot.dead?

          feet_vec = bot.location.block
          cur_pos = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
          if cur_pos != last_dry_pos
            begin
              bot.start_jump
              moved_dry = Nav::Executor.bounded_move_to(
                bot,
                Rosegold::Vec3d.new(last_dry_pos.x + 0.5, last_dry_pos.y.to_f64, last_dry_pos.z + 0.5),
                stuck_timeout_ticks: 25,
                max_duration: 5.seconds,
              )
              unless moved_dry
                opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: true, max_nodes: 800, goal_tolerance: 1)
                Nav::Executor.navigate_to(bot, last_dry_pos, trace, opts, deadline: Time.instant + 10.seconds)
              end
            ensure
              bot.stop_jump if bot.connected?
            end
          end

          return unless bot.connected? && !bot.dead?
          [cur_pos, last_dry_pos].each do |origin|
            FACE_OFFSETS.each do |dx, dy, dz|
              nb = origin.plus(dx, dy, dz)
              next if nb == last_dry_pos || nb == last_dry_pos.plus(0, 1, 0)
              if world.water?(nb)
                plug_hazard(bot, PeekResult.new(false, nb, world.block_name(nb)))
                return
              end
            end
          end
        end

        private def self.plug_hazard(bot, peek : PeekResult) : Bool
          return false unless hpos = peek.hazard_pos
          is_water = peek_is_water?(peek)
          picked = if is_water
                     InventoryMgr.pick_disposable_scaffold(bot) || InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
                   else
                     InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
                   end
          return false unless picked
          if support = Nav::Executor.find_placement_support(bot, hpos)
            against, face = support
            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.place_block_against(against, face)
            bot.wait_ticks(2) if bot.connected?
            return true
          end
          false
        end

        private def self.try_plug_adjacent_hazard(bot, world : Nav::WorldView, target : Rosegold::Vec3i) : Symbol?
          pos = Nav::BlockPos.new(target.x, target.y, target.z)
          peek = peek_dig(world, pos)
          return nil if peek.safe
          return nil unless plug_hazard(bot, peek)
          peek_is_water?(peek) ? :water : :lava
        end

        private def self.lava_search_found_result(
          wp : Brain::Waypoint,
          blocks_dug : Int32,
          torches_placed : Int32,
          lava_plugged : Int32,
          water_plugged : Int32,
          final_y : Int32,
        ) : ToolExecution
          details = {
            "ore"            => JSON::Any.new("lava_search"),
            "found_lava"     => JSON::Any.new(true),
            "blocks_dug"     => JSON::Any.new(blocks_dug.to_i64),
            "torches_placed" => JSON::Any.new(torches_placed.to_i64),
            "lava_plugged"   => JSON::Any.new(lava_plugged.to_i64),
            "water_plugged"  => JSON::Any.new(water_plugged.to_i64),
            "final_y"        => JSON::Any.new(final_y.to_i64),
            "lava_pool"      => JSON::Any.new({
              "x" => JSON::Any.new(wp.x.to_i64),
              "y" => JSON::Any.new(wp.y.to_i64),
              "z" => JSON::Any.new(wp.z.to_i64),
            }),
          }
          ToolExecution.new(true, "Found lava_pool at (#{wp.x}, #{wp.y}, #{wp.z}) (blocks_dug=#{blocks_dug}, y=#{final_y})", details)
        end

        # Returns true when a lava_pool waypoint exists AND is within `range`
        # blocks of the bot.  Used to decide whether to stop digging and
        # transition to the approach/collect phase.
        private def self.lava_pool_within_range?(bot, memory : Brain::Memory?, range : Float64) : Bool
          return false unless memory
          wp = memory.get("lava_pool")
          return false unless wp
          wp_vec = Rosegold::Vec3i.new(wp.x, wp.y, wp.z)
          (wp_vec.centered_3d - bot.location).length <= range
        end

        private def self.record_nearby_lava(bot, memory : Brain::Memory?, radius : Int32 = 24) : Nil
          return unless memory
          return if memory.has?("lava_pool")
          hits = bot.find_blocks("lava", radius: radius, limit: 8)
          hits.each do |snap|
            if snap.properties["level"]? == "0"
              memory.set("lava_pool", bot.world.name, snap.position.x, snap.position.y, snap.position.z)
              return
            end
          end
        end
      {% end %}
    end
  end
end
