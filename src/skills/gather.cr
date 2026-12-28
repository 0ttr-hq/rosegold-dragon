require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "./inventory_mgr"
require "./safety"
require "./build"

module RosegoldDragon
  module Skills
    module Gather
      LEAF_BLOCK_SUFFIXES = ["_leaves"]
      STATION_BLOCKS      = Set{"crafting_table", "furnace"}
      CARDINAL_XZ         = [{1, 0}, {0, 1}, {-1, 0}, {0, -1}]

      CRAFTED_ITEM_NAMES = Set{
        "stick",
        "sticks",
        "planks",
        "any_planks",
        "wooden_pickaxe",
        "stone_pickaxe",
        "iron_pickaxe",
        "diamond_pickaxe",
        "wooden_sword",
        "stone_sword",
        "iron_sword",
        "diamond_sword",
        "wooden_axe",
        "stone_axe",
        "iron_axe",
        "wooden_shovel",
        "stone_shovel",
        "iron_shovel",
        "bucket",
        "flint_and_steel",
        "shield",
        "torch",
      }

      SMELTED_ITEM_NAMES = Set{
        "iron_ingot",
        "gold_ingot",
        "copper_ingot",
        "charcoal",
        "cooked_beef",
        "cooked_porkchop",
        "cooked_mutton",
        "cooked_chicken",
        "cooked_salmon",
        "cooked_cod",
        "cooked_rabbit",
        "baked_potato",
        "glass",
      }

      ORE_DROP_NAMES = Set{"raw_iron", "raw_gold", "diamond"}

      MOB_DROP_NAMES = Set{
        "ender_pearl",
        "beef",
        "porkchop",
        "mutton",
        "chicken",
        "leather",
        "feather",
      }

      FLUID_BUCKET_NAMES = Set{"water_bucket", "lava_bucket"}
      FLUID_BLOCK_NAMES  = Set{"water", "lava", "flowing_water", "flowing_lava"}

      struct TargetResolution
        getter ok : Bool
        getter search_blocks : Array(String)
        getter inv_key : String
        getter any_log : Bool
        getter want_cobble : Bool
        getter needs_pickaxe : Bool
        getter error : String?

        def initialize(
          @ok : Bool,
          @search_blocks : Array(String) = [] of String,
          @inv_key : String = "",
          @any_log : Bool = false,
          @want_cobble : Bool = false,
          @needs_pickaxe : Bool = false,
          @error : String? = nil,
        )
        end
      end

      def self.resolve_target(name : String) : TargetResolution
        clean = name.lchop("minecraft:").strip.downcase
        case clean
        when "log", "any_log"
          TargetResolution.new(true, InventoryMgr::WOOD_LOGS, "log", any_log: true)
        when "cobblestone", "stone"
          TargetResolution.new(true, ["stone", "cobblestone"], "cobblestone", want_cobble: true, needs_pickaxe: true)
        when "coal", "coal_ore", "deepslate_coal_ore"
          TargetResolution.new(true, ["coal_ore", "deepslate_coal_ore"], "coal", needs_pickaxe: true)
        when "sweet_berry_bush", "sweet_berries"
          TargetResolution.new(true, ["sweet_berry_bush"], "sweet_berries")
        when "blaze_rod"
          TargetResolution.new(false, error: "blaze_rod is dropped by blazes: call fight_blazes")
        when "flint"
          TargetResolution.new(false, error: "flint drops from gravel: call gather_blocks with name \"gravel\"")
        else
          if CRAFTED_ITEM_NAMES.includes?(clean)
            TargetResolution.new(false, error: "#{clean} is crafted: call craft_item")
          elsif SMELTED_ITEM_NAMES.includes?(clean)
            TargetResolution.new(false, error: "#{clean} is smelted: call smelt_item")
          elsif ORE_DROP_NAMES.includes?(clean)
            TargetResolution.new(false, error: "#{clean} is mined from ore: call mine_ore")
          elsif MOB_DROP_NAMES.includes?(clean)
            TargetResolution.new(false, error: "#{clean} is a mob drop: call hunt_mobs")
          elsif FLUID_BUCKET_NAMES.includes?(clean)
            TargetResolution.new(false, error: "#{clean} is collected from fluid: call collect_fluid")
          elsif FLUID_BLOCK_NAMES.includes?(clean)
            TargetResolution.new(false, error: "#{clean} is a fluid: call collect_fluid")
          else
            TargetResolution.new(true, [clean], clean)
          end
        end
      end

      struct CandidateBlock
        getter name : String
        getter pos : Nav::BlockPos
        getter under_station : Bool
        getter under_feet_column : Bool
        getter water_adjacent : Bool

        def initialize(
          @name : String,
          @pos : Nav::BlockPos,
          @under_station : Bool = false,
          @under_feet_column : Bool = false,
          @water_adjacent : Bool = false,
        )
        end
      end

      def self.water_adjacent_candidate?(world : Nav::WorldView, pos : Nav::BlockPos) : Bool
        return true if world.water?(pos)
        if Nav::Hazards::SIX_FACE_OFFSETS.any? { |dx, dy, dz| world.water?(pos.plus(dx, dy, dz)) }
          return true
        end

        accessible_stands = 0
        wet_stands = 0
        CARDINAL_XZ.each do |dx, dz|
          (-1..1).each do |dy|
            stand = pos.plus(dx, dy, dz)
            head = stand.plus(0, 1, 0)
            floor = stand.plus(0, -1, 0)
            next unless world.passable?(stand) && world.passable?(head)
            next unless world.solid?(floor) || world.water?(floor)
            accessible_stands += 1
            wet_stands += 1 if world.water?(stand) || world.water?(head)
          end
        end

        accessible_stands > 0 && wet_stands == accessible_stands
      end

      def self.filter_and_sort_candidates(
        candidates : Array(CandidateBlock),
        bot_x : Float64,
        bot_y : Float64,
        bot_z : Float64,
        failed : Set(Nav::BlockPos),
      ) : Array(CandidateBlock)
        eligible = candidates.reject { |c| failed.includes?(c.pos) }
        return [] of CandidateBlock if eligible.empty?

        dry_tier = eligible.reject(&.water_adjacent)
        pool = if !dry_tier.empty?
                 dry_clean = dry_tier.reject { |c| c.under_station || c.under_feet_column }
                 if !dry_clean.empty?
                   dry_clean
                 else
                   dry_no_station = dry_tier.reject(&.under_station)
                   dry_no_station.empty? ? dry_tier : dry_no_station
                 end
               else
                 clean_tier = eligible.reject { |c| c.under_station || c.under_feet_column }
                 if !clean_tier.empty?
                   clean_tier
                 else
                   no_station = eligible.reject(&.under_station)
                   no_station.empty? ? eligible : no_station
                 end
               end

        floor_y = bot_y.floor
        pool.sort_by do |c|
          dy = (c.pos.y - floor_y).abs
          horiz = Math.hypot((c.pos.x + 0.5) - bot_x, (c.pos.z + 0.5) - bot_z)
          reachable_tier = dy <= 3 ? 0 : 1
          {reachable_tier, horiz + dy * 2.0, c.pos.y}
        end
      end

      def self.first_blocking_block(
        world : Nav::WorldView,
        eyes_x : Float64,
        eyes_y : Float64,
        eyes_z : Float64,
        target : Nav::BlockPos,
      ) : Nav::BlockPos?
        tx = target.x + 0.5
        ty = target.y + 0.5
        tz = target.z + 0.5
        dx = tx - eyes_x
        dy = ty - eyes_y
        dz = tz - eyes_z
        dist = Math.sqrt(dx * dx + dy * dy + dz * dz)
        return nil if dist < 0.25

        steps = (dist / 0.2).floor.to_i32
        1.upto(steps) do |i|
          t = (i * 0.2) / dist
          break if t >= 0.98
          px = (eyes_x + dx * t).floor.to_i32
          py = (eyes_y + dy * t).floor.to_i32
          pz = (eyes_z + dz * t).floor.to_i32
          pos = Nav::BlockPos.new(px, py, pz)
          next if pos == target
          return pos if world.solid?(pos)
        end
        nil
      end

      def self.safe_collected_count(inv_before : Int32, inv_after : Int32) : Int32
        Math.max(0, inv_after - inv_before)
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.run(
          bot,
          name : String,
          count : Int32,
          max_radius : Int32 = 48,
          trace : Telemetry::Trace? = nil,
          seal_staircase : Bool = false,
          daytime : Bool = true,
        ) : ToolExecution
          clean = name.lchop("minecraft:").strip.downcase
          resolved = resolve_target(clean)
          unless resolved.ok
            err = resolved.error || "#{clean} is not a gatherable block"
            return ToolExecution.new(false, err, {
              "block_name"  => JSON::Any.new(clean),
              "stop_reason" => JSON::Any.new("not_a_block"),
            })
          end

          any_log = resolved.any_log
          want_cobble = resolved.want_cobble
          needs_pickaxe = resolved.needs_pickaxe
          inv_key = resolved.inv_key
          search_blocks = resolved.search_blocks

          inv_before = count_target(bot, inv_key, any_log)
          target_total = inv_before + count
          broken_count = 0
          attempts = 0
          max_attempts = Math.max(count * 4, 14)
          staircase_dug = false
          failed_targets = Set(Nav::BlockPos).new
          consecutive_failures = 0
          stop_reason : String? = nil
          deadline = Time.instant + 75.seconds
          world = Nav::RosegoldWorldView.new(bot)
          start_vec = bot.location.block
          last_dry_pos = Nav::BlockPos.new(start_vec.x, start_vec.y, start_vec.z)
          was_dry = !bot_in_water?(bot, world)
          flooded = false

          while bot.connected? && !bot.dead? && count_target(bot, inv_key, any_log) < target_total && attempts < max_attempts && Time.instant < deadline
            attempts += 1
            Safety.check_and_react(bot, trace)
            break unless bot.connected? && !bot.dead?

            if bot_in_water?(bot, world)
              if was_dry || bot.world.eye_in_water?(bot.eyes)
                flooded = true
                stop_reason = "flooded"
                recover_from_flood(bot, world, last_dry_pos, trace)
                break
              end
            else
              fv = bot.location.block
              last_dry_pos = Nav::BlockPos.new(fv.x, fv.y, fv.z)
              was_dry = true
            end

            loc = bot.location
            raw_snaps = find_candidates(bot, search_blocks, max_radius)
            cands = build_candidate_list(bot, world, raw_snaps, loc)
            filtered = filter_and_sort_candidates(cands, loc.x, loc.y, loc.z, failed_targets)

            nearest_dist = if first = filtered.first?
                             dx = (first.pos.x + 0.5) - loc.x
                             dy = (first.pos.y + 0.5) - loc.y
                             dz = (first.pos.z + 0.5) - loc.z
                             Math.sqrt(dx * dx + dy * dy + dz * dz)
                           else
                             Float64::INFINITY
                           end

            if want_cobble && !staircase_dug && (filtered.empty? || nearest_dist > 6.0 || consecutive_failures >= 3)
              staircase_dug = true
              found_stone, stair_flooded = dig_staircase_for_stone(bot, trace, failed_targets, seal_behind: seal_staircase)
              if stair_flooded
                flooded = true
                stop_reason = "flooded"
                break
              end
              if found_stone
                consecutive_failures = 0
              end
              loc = bot.location
              raw_snaps = find_candidates(bot, search_blocks, max_radius)
              cands = build_candidate_list(bot, world, raw_snaps, loc)
              filtered = filter_and_sort_candidates(cands, loc.x, loc.y, loc.z, failed_targets)
            end

            if filtered.empty?
              stop_reason ||= "no_candidates"
              break
            end

            target_cand = filtered.first
            target_pos = target_cand.pos
            target = Rosegold::Vec3i.new(target_pos.x, target_pos.y, target_pos.z)

            approached = approach_target(bot, world, target, trace, daytime: daytime)
            unless approached
              clear_obstructing_leaves(bot)
              approached = approach_target(bot, world, target, trace, daytime: daytime)
            end
            unless approached && (target.centered_3d - bot.eyes).length <= 4.5
              failed_targets.add(target_pos)
              consecutive_failures += 1
              stop_reason = "out_of_reach"
              break if consecutive_failures >= 3 && (!want_cobble || staircase_dug)
              next
            end

            InventoryMgr.equip_best_tool(bot, target_cand.name)
            if needs_pickaxe
              unless ensure_pickaxe_equipped(bot)
                stop_reason = "no_pickaxe"
                break
              end
            end

            eyes = bot.eyes
            if blocker_pos = first_blocking_block(world, eyes.x, eyes.y, eyes.z, target_pos)
              blocker_name = world.block_name(blocker_pos).try(&.lchop("minecraft:"))
              if blocker_name.nil? || STATION_BLOCKS.includes?(blocker_name) || !Nav::Hazards.safe_to_dig?(world, blocker_pos)
                failed_targets.add(target_pos)
                consecutive_failures += 1
                stop_reason = "blocked_by_#{blocker_name || "obstacle"}"
                break if consecutive_failures >= 3 && (!want_cobble || staircase_dug)
                next
              else
                blocker_vec = Rosegold::Vec3i.new(blocker_pos.x, blocker_pos.y, blocker_pos.z)
                InventoryMgr.equip_best_tool(bot, blocker_name)
                mine_block_confirmed(bot, blocker_vec, blocker_name, allow_clear_blocker: false)
                InventoryMgr.equip_best_tool(bot, target_cand.name)
              end
            end

            before_dig_inv = count_target(bot, inv_key, any_log)
            broken, reason = mine_block_confirmed(bot, target, target_cand.name)
            if bot_in_water?(bot, world) && (was_dry || bot.world.eye_in_water?(bot.eyes))
              flooded = true
              stop_reason = "flooded"
              recover_from_flood(bot, world, last_dry_pos, trace)
              break
            end
            if broken
              broken_count += 1
              collect_drops(bot, world, target, inv_key, any_log, target_total)
              after_dig_inv = count_target(bot, inv_key, any_log)
              if !want_cobble || after_dig_inv > before_dig_inv
                consecutive_failures = 0
              else
                failed_targets.add(target_pos)
                consecutive_failures += 1
                stop_reason = "no_drop_collected"
              end
            else
              failed_targets.add(target_pos)
              consecutive_failures += 1
              stop_reason = reason
              clear_obstructing_leaves(bot) if reason == "no_los_or_out_of_reach"
            end

            if consecutive_failures >= 3 && (!want_cobble || staircase_dug)
              stop_reason ||= "consecutive_failures"
              break
            end
          end

          if broken_count > 0 && count_target(bot, inv_key, any_log) < target_total && bot.connected? && !bot.dead? && !flooded
            sweep_nearby_drops(bot, world, inv_key, any_log, target_total)
          end

          inv_after = count_target(bot, inv_key, any_log)
          collected = safe_collected_count(inv_before, inv_after)
          missing = Math.max(0, count - collected)
          died = bot.dead?
          stop_reason = "bot_died" if died
          ok = !flooded && !died && collected >= count

          details = {
            "block_name"       => JSON::Any.new(clean),
            "requested"        => JSON::Any.new(count.to_i64),
            "collected"        => JSON::Any.new(collected.to_i64),
            "missing"          => JSON::Any.new(missing.to_i64),
            "broken_count"     => JSON::Any.new(broken_count.to_i64),
            "inventory_before" => JSON::Any.new(inv_before.to_i64),
            "inventory_after"  => JSON::Any.new(inv_after.to_i64),
            "attempts"         => JSON::Any.new(attempts.to_i64),
            "flooded"          => JSON::Any.new(flooded),
            "died"             => JSON::Any.new(died),
            "stop_reason"      => JSON::Any.new(stop_reason || ""),
          }
          summary = if ok
                      "Gathered #{collected}/#{count} #{clean} (broken=#{broken_count}, total=#{inv_after})"
                    elsif died
                      "Gathered #{collected}/#{count} #{clean} (died during call, broken=#{broken_count}, total=#{inv_after})"
                    else
                      "Gathered #{collected}/#{count} #{clean} (#{missing} still missing, broken=#{broken_count}, total=#{inv_after}, reason=#{stop_reason || "incomplete"})"
                    end
          ToolExecution.new(ok, summary, details)
        end

        private def self.bot_in_water?(bot, world : Nav::WorldView) : Bool
          return false unless bot.connected?
          fv = bot.location.block
          feet = Nav::BlockPos.new(fv.x, fv.y, fv.z)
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

          fv = bot.location.block
          cur_pos = Nav::BlockPos.new(fv.x, fv.y, fv.z)
          if cur_pos != last_dry_pos
            begin
              bot.start_jump
              bot.move_to(Rosegold::Vec3d.new(last_dry_pos.x + 0.5, last_dry_pos.y.to_f64, last_dry_pos.z + 0.5), stuck_timeout_ticks: 25)
            rescue Rosegold::Physics::MovementStuck
              opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: true, max_nodes: 800, goal_tolerance: 1)
              Nav::Executor.navigate_to(bot, last_dry_pos, trace, opts)
            ensure
              bot.stop_jump if bot.connected?
            end
          end

          return unless bot.connected? && !bot.dead?
          [cur_pos, last_dry_pos].each do |origin|
            Nav::Hazards::SIX_FACE_OFFSETS.each do |dx, dy, dz|
              nb = origin.plus(dx, dy, dz)
              next if nb == last_dry_pos || nb == last_dry_pos.plus(0, 1, 0)
              next unless world.water?(nb)
              next unless InventoryMgr.pick_disposable_scaffold(bot) || InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
              if support = Nav::Executor.find_placement_support(bot, nb)
                against, face = support
                bot.stop_digging
                bot.wait_tick if bot.connected?
                bot.place_block_against(against, face)
                bot.wait_ticks(2) if bot.connected?
                return
              end
            end
          end
        end

        private def self.build_candidate_list(
          bot,
          world : Nav::WorldView,
          snaps : Array(Rosegold::Bot::BlockSnapshot),
          loc : Rosegold::Vec3d,
        ) : Array(CandidateBlock)
          feet = loc.block
          snaps.map do |snap|
            above_name = bot.block_at(snap.position.up).try(&.name.lchop("minecraft:"))
            under_station = !above_name.nil? && STATION_BLOCKS.includes?(above_name)
            under_feet = snap.position.x == feet.x && snap.position.z == feet.z && snap.position.y < feet.y
            pos = Nav::BlockPos.new(snap.position.x, snap.position.y, snap.position.z)
            CandidateBlock.new(
              name: snap.name,
              pos: pos,
              under_station: under_station,
              under_feet_column: under_feet,
              water_adjacent: water_adjacent_candidate?(world, pos),
            )
          end
        end

        private def self.ensure_pickaxe_equipped(bot) : Bool
          held = bot.main_hand
          return true if !held.empty? && InventoryMgr::PICKAXES.includes?(held.name.lchop("minecraft:"))

          inv = InventoryMgr.snapshot_inventory(bot)
          pick = InventoryMgr::PICKAXES.find { |p| inv.fetch(p, 0) > 0 }
          return false unless pick

          bot.inventory.pick(pick)
          bot.wait_tick if bot.connected?
          held_after = bot.main_hand
          !held_after.empty? && InventoryMgr::PICKAXES.includes?(held_after.name.lchop("minecraft:"))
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
            Fiber.yield
          end
          results
        end

        private def self.approach_target(
          bot,
          world : Nav::WorldView,
          target : Rosegold::Vec3i,
          trace : Telemetry::Trace?,
          daytime : Bool = true,
        ) : Bool
          center = target.centered_3d
          return true if (center - bot.eyes).length <= 4.0

          # Prefer 3D A* when target is further than immediate reach
          if (center - bot.eyes).length > 4.2
            start_loc = bot.location
            goal = Nav::BlockPos.new(target.x, target.y, target.z)
            profile = Nav::Hazards.profile(bot.world.name)
            opts = Nav::PathOptions.new(
              allow_dig: true,
              allow_bridge: false,
              allow_pillar: false,
              max_nodes: 2500,
              max_radius: 48,
              goal_tolerance: 2,
              hazard_profile: profile,
              max_water_depth: 1,
            )
            Nav::Executor.navigate_to(bot, goal, trace, opts)
            return true if (center - bot.eyes).length <= 4.3

            # If sealed in a shelter or underground during daytime, retry with full dig/pillar/bridge.
            if daytime && (bot.location - start_loc).length < 1.0
              escape_opts = Nav::PathOptions.new(
                allow_dig: true,
                allow_bridge: true,
                allow_pillar: true,
                max_nodes: 8000,
                max_radius: 48,
                goal_tolerance: 2,
                hazard_profile: profile,
                max_water_depth: 1,
              )
              Nav::Executor.navigate_to(bot, goal, trace, escape_opts)
              return true if (center - bot.eyes).length <= 4.3

              if (bot.location - start_loc).length < 1.0
                if escape_sealed_upward(bot, trace, profile)
                  Nav::Executor.navigate_to(bot, goal, trace, escape_opts)
                  return true if (center - bot.eyes).length <= 4.3
                end
              end
            end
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

            dest_vec = goal_vec.block
            dest_blk = Nav::BlockPos.new(dest_vec.x, dest_vec.y, dest_vec.z)
            if Nav::Hazards.water_depth(world, dest_blk, 2) > 1 || world.water?(dest_blk.plus(0, 1, 0))
              return false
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

        def self.escape_sealed_upward(
          bot,
          trace : Telemetry::Trace?,
          profile : Nav::Hazards::Profile,
        ) : Bool
          start_loc = bot.location
          feet = start_loc.block
          escape_opts = Nav::PathOptions.new(
            allow_dig: true,
            allow_bridge: true,
            allow_pillar: true,
            max_nodes: 6000,
            max_radius: 24,
            goal_tolerance: 2,
            hazard_profile: profile,
            max_water_depth: 1,
          )
          CARDINAL_XZ.each do |dx, dz|
            break unless bot.connected? && !bot.dead?
            up_goal = Nav::BlockPos.new(feet.x + dx * 8, feet.y + 8, feet.z + dz * 8)
            Nav::Executor.navigate_to(bot, up_goal, trace, escape_opts)
            return true if (bot.location - start_loc).length >= 1.5
          end
          false
        end

        # Digs a safe 1x2 staircase downward (checking hazards and water before every dig) until exposing stone.
        private def self.dig_staircase_for_stone(
          bot,
          trace : Telemetry::Trace?,
          failed_targets : Set(Nav::BlockPos),
          seal_behind : Bool = false,
        ) : {Bool, Bool}
          world = Nav::RosegoldWorldView.new(bot)
          sealed = false
          steps_done = 0
          init_vec = bot.location.block
          last_dry_pos = Nav::BlockPos.new(init_vec.x, init_vec.y, init_vec.z)

          CARDINAL_XZ.each do |dx, dz|
            16.times do
              break unless bot.connected? && !bot.dead?
              if bot_in_water?(bot, world)
                recover_from_flood(bot, world, last_dry_pos, trace)
                return {false, true}
              end
              fv = bot.location.block
              last_dry_pos = Nav::BlockPos.new(fv.x, fv.y, fv.z)

              Safety.check_and_react(bot, trace)
              if bot_in_water?(bot, world)
                recover_from_flood(bot, world, last_dry_pos, trace)
                return {false, true}
              end

              feet_vec = bot.location.block
              feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
              next_col = feet.plus(dx, -1, dz)

              # Ensure landing floor below next_col is solid and not hazardous/void/water
              landing_floor = next_col.plus(0, -1, 0)
              break if Nav::Hazards.void?(world, landing_floor.y)
              floor_blk = world.block_name(landing_floor)
              break unless floor_blk && world.solid?(landing_floor) && !Nav::Hazards.hazard?(floor_blk) && !world.water?(landing_floor)
              break if world.water?(feet.plus(dx, 2, dz))

              cells = [
                feet.plus(dx, 1, dz),
                feet.plus(dx, 0, dz),
                next_col,
              ]

              safe = cells.all? do |c|
                blk_name = world.block_name(c)
                next false unless blk_name
                next false if Nav::Hazards.hazard?(blk_name) || world.water?(c)
                world.passable?(c) || Nav::Hazards.safe_to_dig?(world, c)
              end
              break unless safe

              hit_stone = false
              cells.each do |c|
                vec = Rosegold::Vec3i.new(c.x, c.y, c.z)
                blk = bot.block_at(vec)
                next unless blk && !Nav::WorldView.non_solid_block?(blk.name)
                if (blk.name == "stone" || blk.name == "cobblestone") && !failed_targets.includes?(c)
                  hit_stone = true
                  break
                end
                InventoryMgr.equip_best_tool(bot, blk.name)
                mine_block_confirmed(bot, vec, blk.name)
                if bot_in_water?(bot, world)
                  recover_from_flood(bot, world, last_dry_pos, trace)
                  return {false, true}
                end
              end

              return {true, false} if hit_stone

              # Step down into the dug staircase
              begin
                bot.move_to(Rosegold::Vec3d.new(next_col.x + 0.5, next_col.y.to_f64, next_col.z + 0.5), stuck_timeout_ticks: 25)
                if bot_in_water?(bot, world)
                  recover_from_flood(bot, world, last_dry_pos, trace)
                  return {false, true}
                end
                last_dry_pos = next_col
                steps_done += 1
                if seal_behind && !sealed && steps_done == 2
                  Build.seal_staircase_behind(bot, next_col, dx, dz)
                  sealed = true
                end
              rescue Rosegold::Physics::MovementStuck
                break
              end
            end
          end

          {false, false}
        end

        private def self.mine_block_confirmed(
          bot,
          target : Rosegold::Vec3i,
          expected_name : String,
          allow_clear_blocker : Bool = true,
        ) : {Bool, String}
          current = bot.block_at(target)
          return {true, "already_gone"} if current.nil? || current.name == "air" || current.name != expected_name

          bot.look_at(target.centered_3d)
          est_ticks = begin
            bot.estimated_break_ticks(expected_name)
          rescue
            80
          end
          max_ticks = est_ticks + 25
          broken = false
          reason = "dig_timeout"
          nil_target_ticks = 0
          world = Nav::RosegoldWorldView.new(bot)
          retry_blocker : {Rosegold::Vec3i, String}? = nil

          begin
            bot.start_digging
            max_ticks.times do |tick_idx|
              break unless bot.connected?
              bot.wait_tick
              check = bot.block_at(target)
              if check.nil? || check.name == "air" || check.name != expected_name
                broken = true
                reason = "ok"
                break
              end

              if tick_idx >= 2
                actual = bot.block_break_target
                if actual && actual != target
                  actual_name = bot.block_at(actual).try(&.name.lchop("minecraft:"))
                  if actual_name && STATION_BLOCKS.includes?(actual_name)
                    reason = "blocked_by_#{actual_name}"
                  elsif actual_name && allow_clear_blocker && Nav::Hazards.safe_to_dig?(world, Nav::BlockPos.new(actual.x, actual.y, actual.z))
                    retry_blocker = {actual, actual_name}
                    reason = "wrong_block_in_los"
                  else
                    reason = "wrong_block_in_los"
                  end
                  break
                elsif actual.nil? && bot.block_break_progress == 0.0_f32
                  nil_target_ticks += 1
                  if nil_target_ticks >= 10
                    reason = "no_los_or_out_of_reach"
                    break
                  end
                else
                  nil_target_ticks = 0
                end
              end
            end
          ensure
            bot.stop_digging if bot.connected?
          end

          bot.wait_tick if bot.connected?

          if !broken && allow_clear_blocker && (rb = retry_blocker)
            b_pos, b_name = rb
            InventoryMgr.equip_best_tool(bot, b_name)
            mine_block_confirmed(bot, b_pos, b_name, allow_clear_blocker: false)
            InventoryMgr.equip_best_tool(bot, expected_name)
            return mine_block_confirmed(bot, target, expected_name, allow_clear_blocker: false)
          end

          {broken, reason}
        end

        private def self.safe_item_drop?(world : Nav::WorldView, pos : Rosegold::Vec3d) : Bool
          bvec = pos.block
          ipos = Nav::BlockPos.new(bvec.x, bvec.y, bvec.z)
          return false if Nav::Hazards.lethal?(world.block_name(ipos))
          Nav::Hazards.water_depth(world, ipos, 2) <= 1
        end

        private def self.collect_drops(
          bot,
          world : Nav::WorldView,
          target : Rosegold::Vec3i,
          clean : String,
          any_log : Bool,
          target_total : Int32,
        ) : Nil
          begin
            bot.move_to(target.centered_floor.with_y(bot.location.y), stuck_timeout_ticks: 20)
          rescue Rosegold::Physics::MovementStuck
            # Continue to item scan
          end

          22.times do
            break unless bot.connected? && !bot.dead?
            break if count_target(bot, clean, any_log) >= target_total

            if item_ent = bot.nearest_entity(max_distance: 6.0) { |e| e.type == "item" && safe_item_drop?(world, e.position) }
              dest_y = (item_ent.position.y - bot.location.y).abs <= 1.2 ? item_ent.position.y : bot.location.y
              begin
                bot.move_to(item_ent.position.with_y(dest_y), stuck_timeout_ticks: 15)
                bot.wait_ticks(2) if bot.connected?
              rescue Rosegold::Physics::MovementStuck
                bot.wait_tick
              end
            else
              bot.wait_tick
            end
          end
        end

        private def self.sweep_nearby_drops(
          bot,
          world : Nav::WorldView,
          clean : String,
          any_log : Bool,
          target_total : Int32,
        ) : Nil
          25.times do
            break unless bot.connected? && !bot.dead?
            break if count_target(bot, clean, any_log) >= target_total

            if item_ent = bot.nearest_entity(max_distance: 6.0) { |e| e.type == "item" && safe_item_drop?(world, e.position) }
              dest_y = (item_ent.position.y - bot.location.y).abs <= 1.2 ? item_ent.position.y : bot.location.y
              begin
                bot.move_to(item_ent.position.with_y(dest_y), stuck_timeout_ticks: 15)
                bot.wait_ticks(2) if bot.connected?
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
            mine_block_confirmed(bot, pos, blk.name, allow_clear_blocker: false)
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
      {% end %}
    end
  end
end
