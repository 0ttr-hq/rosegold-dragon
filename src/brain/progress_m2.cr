require "json"
require "./memory"
require "../nav/world_view"
require "../nav/hazards"
require "../skills/inventory_mgr"
require "../skills/craft_smelt"

module RosegoldDragon
  module Brain
    module ProgressM2
      CARDINALS = ["north", "east", "south", "west"]

      enum Stage
        S0BaseKit
        S1Iron
        S2Kit
        S3Portal
        S4Enter
        S5Fortress
        S6Rods
        S7Pearls

        def id : String
          case self
          when S0BaseKit  then "m2.s0_base_kit"
          when S1Iron     then "m2.s1_iron"
          when S2Kit      then "m2.s2_kit"
          when S3Portal   then "m2.s3_portal"
          when S4Enter    then "m2.s4_enter"
          when S5Fortress then "m2.s5_fortress"
          when S6Rods     then "m2.s6_rods"
          when S7Pearls   then "m2.s7_pearls"
          else                 "m2.s0_base_kit"
          end
        end

        def short_name : String
          case self
          when S0BaseKit  then "S0"
          when S1Iron     then "S1"
          when S2Kit      then "S2"
          when S3Portal   then "S3"
          when S4Enter    then "S4"
          when S5Fortress then "S5"
          when S6Rods     then "S6"
          when S7Pearls   then "S7"
          else                 "S0"
          end
        end
      end

      struct Flags
        property nearby_crafting_table : Bool
        property nearby_furnace : Bool
        property portal_lit : Bool
        property entered_nether : Bool
        property gravel_broken : Int32
        property nether_dir_index : Int32
        property nether_legs_in_dir : Int32
        property nearby_obsidian : Bool
        property nearby_lava : Bool
        property nearby_water : Bool
        property nearby_gravel : Bool
        property nearby_passive_food : Bool
        property nearby_berries : Bool
        property last_hunt_failed : Bool
        property offhand_shield : Bool
        property health : Float64
        property food_bar : Int32
        property time_of_day : Int64
        property in_shelter : Bool
        property nearest_threat_dist : Float64?
        property turns_in_stage : Int32
        property consecutive_same_rec : Int32
        property recent_tool_failures : Int32
        property last_tool : String?
        property last_tool_noop : Bool
        property death_age_seconds : Int32?
        property death_distance : Float64?
        property death_recovery_attempts : Int32
        property death_cause_drowning : Bool
        property death_waypoint_hazardous : Bool
        property passed_s0 : Bool
        property explore_direction : String
        property lava_search_turns : Int32
        property bot_y : Int32
        property consecutive_gather_out_of_reach : Int32
        property last_lava_search_blocked : Bool

        def initialize(
          @nearby_crafting_table : Bool = false,
          @nearby_furnace : Bool = false,
          @portal_lit : Bool = false,
          @entered_nether : Bool = false,
          @gravel_broken : Int32 = 0,
          @nether_dir_index : Int32 = 0,
          @nether_legs_in_dir : Int32 = 0,
          @nearby_obsidian : Bool = false,
          @nearby_lava : Bool = false,
          @nearby_water : Bool = false,
          @nearby_gravel : Bool = false,
          @nearby_passive_food : Bool = false,
          @nearby_berries : Bool = false,
          @last_hunt_failed : Bool = false,
          @offhand_shield : Bool = false,
          @health : Float64 = 20.0,
          @food_bar : Int32 = 20,
          @time_of_day : Int64 = 0_i64,
          @in_shelter : Bool = false,
          @nearest_threat_dist : Float64? = nil,
          @turns_in_stage : Int32 = 0,
          @consecutive_same_rec : Int32 = 0,
          @recent_tool_failures : Int32 = 0,
          @last_tool : String? = nil,
          @last_tool_noop : Bool = false,
          @death_age_seconds : Int32? = nil,
          @death_distance : Float64? = nil,
          @death_recovery_attempts : Int32 = 0,
          @death_cause_drowning : Bool = false,
          @death_waypoint_hazardous : Bool = false,
          @passed_s0 : Bool = false,
          @explore_direction : String = "east",
          @lava_search_turns : Int32 = 0,
          @bot_y : Int32 = 64,
          @consecutive_gather_out_of_reach : Int32 = 0,
          @last_lava_search_blocked : Bool = false,
        )
        end
      end

      struct Evaluation
        getter stage : Stage
        getter phase : String
        getter progress : Hash(String, JSON::Any)
        getter recommended : String
        getter fallback : String
        getter goal_text : String
        getter complete_m2 : Bool

        def initialize(
          @stage : Stage,
          @phase : String,
          @progress : Hash(String, JSON::Any),
          @recommended : String,
          @fallback : String,
          @goal_text : String,
          @complete_m2 : Bool,
        )
        end
      end

      def self.night_overworld?(dimension : String, time_of_day : Int64) : Bool
        return false unless dimension.lchop("minecraft:") == "overworld"
        tod = time_of_day.abs % 24_000_i64
        tod >= 12_500_i64 && tod <= 23_000_i64
      end

      def self.death_waypoint_hazardous?(world : Nav::WorldView, pos : Nav::BlockPos) : Bool
        head = pos.plus(0, 1, 0)
        world.water?(pos) ||
          world.water?(head) ||
          Nav::Hazards.lethal?(world.block_name(pos)) ||
          Nav::Hazards.lethal?(world.block_name(head))
      end

      def self.trapped_underground?(dim : String, bot_y : Int32, stage : Stage, recommended : String) : Bool
        return false unless dim.lchop("minecraft:") == "overworld"
        return false unless bot_y < 40
        recommended.starts_with?("gather_blocks {\"name\": \"log\"") ||
          recommended.starts_with?("collect_fluid {\"fluid\": \"water\"") ||
          recommended.starts_with?("wait_or_unstuck ")
      end

      def self.evaluate(
        inventory : Hash(String, Int32),
        dimension : String,
        memory : Memory,
        flags : Flags = Flags.new,
      ) : Evaluation
        dim = dimension.lchop("minecraft:")
        in_nether = dim == "the_nether"
        been_to_nether = in_nether || flags.entered_nether

        has_table_present = flags.nearby_crafting_table || inv_count(inventory, "crafting_table") > 0
        has_furnace_present = flags.nearby_furnace || inv_count(inventory, "furnace") > 0
        can_make_table = Skills::InventoryMgr.total_planks(inventory) >= 4 || Skills::InventoryMgr.total_logs(inventory) >= 1
        can_make_furnace = inv_count(inventory, "cobblestone") >= 8
        has_table = has_table_present || (flags.passed_s0 && can_make_table)
        has_furnace = has_furnace_present || (flags.passed_s0 && can_make_furnace)
        has_stone_or_better_pick = ["stone_pickaxe", "iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"].any? do |item|
          inv_count(inventory, item) > 0
        end
        has_sword = ["stone_sword", "iron_sword", "diamond_sword", "netherite_sword"].any? do |item|
          inv_count(inventory, item) > 0
        end
        food_count = Skills::InventoryMgr.total_food_count(inventory)
        has_base_tools = has_stone_or_better_pick && has_sword
        s0_done = flags.passed_s0 ? has_base_tools : (has_table && has_furnace && has_base_tools)

        has_iron_pick = ["iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"].any? do |item|
          inv_count(inventory, item) > 0
        end
        has_bucket = ["bucket", "water_bucket", "lava_bucket"].any? { |item| inv_count(inventory, item) > 0 }
        has_flint_and_steel = inv_count(inventory, "flint_and_steel") > 0
        has_shield = inv_count(inventory, "shield") > 0 || flags.offhand_shield

        iron_ingots = inv_count(inventory, "iron_ingot")
        raw_iron = inv_count(inventory, "raw_iron")
        iron_needed_for_kit = (has_iron_pick ? 0 : 3) + (has_bucket ? 0 : 3) + (has_flint_and_steel ? 0 : 1)
        s1_done = iron_ingots >= iron_needed_for_kit

        cobble = inv_count(inventory, "cobblestone")
        flint = inv_count(inventory, "flint")
        obsidian = inv_count(inventory, "obsidian")
        water_bucket = inv_count(inventory, "water_bucket")
        empty_buckets = inv_count(inventory, "bucket")
        blaze_rods = inv_count(inventory, "blaze_rod")
        ender_pearls = inv_count(inventory, "ender_pearl")

        s2_done = has_iron_pick && has_bucket && has_flint_and_steel && cobble >= 32
        s3_done = flags.portal_lit && memory.has?("home_portal")
        s5_done = memory.has?("fortress")

        dir_idx = flags.nether_dir_index + (flags.nether_legs_in_dir >= 4 ? 1 : 0)
        cur_dir = CARDINALS[dir_idx % 4]
        next_dir = CARDINALS[(dir_idx + 1) % 4]

        exp_dir = CARDINALS.includes?(flags.explore_direction) ? flags.explore_direction : "east"
        exp_step = "explore {\"distance\": 32, \"direction\": \"#{exp_dir}\"}"
        is_night = night_overworld?(dim, flags.time_of_day)

        stage, stage_rec, stage_fb, complete_m2 =
          if been_to_nether && blaze_rods >= 6
            rec = if ender_pearls >= 16
                    "done {}"
                  else
                    "hunt_mobs {\"mob_type\": \"enderman\", \"count\": #{16 - ender_pearls}}"
                  end
            {Stage::S7Pearls, rec, "mine_ore {\"ore\": \"gold\", \"count\": 8}", true}
          elsif in_nether && s5_done
            needed_rods = Math.max(1, 6 - blaze_rods)
            {
              Stage::S6Rods,
              "fight_blazes {\"count\": #{needed_rods}, \"max_time_s\": 120}",
              "eat_food {} or retreat {\"to\": \"cover\"}, or nether_travel {\"direction\": \"#{cur_dir}\", \"distance\": 32, \"mode\": \"surface\"}",
              false,
            }
          elsif in_nether
            {
              Stage::S5Fortress,
              "nether_travel {\"direction\": \"#{cur_dir}\", \"distance\": 64, \"mode\": \"tunnel\"}",
              "nether_travel {\"direction\": \"#{next_dir}\", \"distance\": 64, \"mode\": \"tunnel\"}",
              false,
            }
          elsif s3_done || flags.portal_lit
            rec = if food_count < 6
                    if flags.nearby_berries
                      "gather_blocks {\"name\": \"sweet_berry_bush\", \"count\": #{Math.max(2, 6 - food_count)}}"
                    elsif flags.nearby_passive_food && !flags.last_hunt_failed
                      "hunt_mobs {\"mob_type\": \"food\", \"count\": 4}"
                    else
                      exp_step
                    end
                  else
                    "enter_portal {}"
                  end
            fb = if wp = memory.get("home_portal")
                   "move_to {\"x\": #{wp.x}, \"y\": #{wp.y}, \"z\": #{wp.z}} then enter_portal {}"
                 else
                   exp_step
                 end
            {Stage::S4Enter, rec, fb, false}
          elsif s2_done && has_sword
            rec, fb = s3_recommendation(flags, memory, obsidian, exp_dir, is_night, water_bucket, empty_buckets)
            {Stage::S3Portal, rec, fb, false}
          elsif !s0_done
            rec = s0_recommended(inventory, has_table, has_furnace, has_stone_or_better_pick, has_sword)
            {Stage::S0BaseKit, rec, exp_step, false}
          elsif !s1_done
            deficit = iron_needed_for_kit - iron_ingots
            rec = if raw_iron >= deficit
                    if !Skills::Smelt.has_fuel?(inventory)
                      if Skills::InventoryMgr.total_logs(inventory) == 0 &&
                         Skills::InventoryMgr.total_planks(inventory) == 0 &&
                         (flags.bot_y < 56 || is_night)
                        "mine_ore {\"ore\": \"coal\", \"count\": 2}"
                      else
                        "gather_blocks {\"name\": \"log\", \"count\": 4}"
                      end
                    elsif !has_furnace_present && cobble < 8
                      "gather_blocks {\"name\": \"cobblestone\", \"count\": #{Math.min(64, 8 - cobble + 4)}}"
                    elsif !has_furnace_present && !has_table_present && Skills::Craft.logs_needed_for("crafting_table", 1, inventory) > 0
                      "gather_blocks {\"name\": \"log\", \"count\": 4}"
                    else
                      "smelt_item {\"input\": \"raw_iron\", \"count\": #{deficit}}"
                    end
                  else
                    "mine_ore {\"ore\": \"iron\", \"count\": #{deficit - raw_iron}}"
                  end
            {Stage::S1Iron, rec, "#{exp_step} then mine_ore {\"ore\": \"iron\", \"count\": #{deficit}}", false}
          elsif !s2_done
            rec = s2_recommended(inventory, has_iron_pick, has_bucket, has_flint_and_steel, has_shield, iron_ingots, flint, cobble, needs_table_wood: !has_table_present)
            {Stage::S2Kit, rec, exp_step, false}
          else
            rec, fb = s3_recommendation(flags, memory, obsidian, exp_dir, is_night, water_bucket, empty_buckets)
            {Stage::S3Portal, rec, fb, false}
          end

        has_pickaxe = has_stone_or_better_pick || inv_count(inventory, "wooden_pickaxe") > 0
        iron_deficit = Math.max(0, iron_needed_for_kit - iron_ingots)

        recommended, fallback, urgent_survival = apply_survival_priority(
          stage: stage,
          stage_rec: stage_rec,
          stage_fb: stage_fb,
          inventory: inventory,
          dim: dim,
          in_nether: in_nether,
          memory: memory,
          flags: flags,
          food_count: food_count,
          has_sword: has_sword,
          has_stone_or_better_pick: has_stone_or_better_pick,
          has_pickaxe: has_pickaxe,
          raw_iron: raw_iron,
          iron_deficit: iron_deficit,
          cobble: cobble,
          cur_dir: cur_dir,
          exp_dir: exp_dir,
          exp_step: exp_step,
          water_bucket: water_bucket,
          empty_buckets: empty_buckets,
        )

        if flags.consecutive_gather_out_of_reach >= 2 && recommended.starts_with?("gather_blocks ")
          fb_primary = fallback.split(" then ", 2).first
          recommended = fb_primary == recommended ? exp_step : fb_primary
          next_explore_dir = CARDINALS[((CARDINALS.index(exp_dir) || 0) + 1) % 4]
          fallback = in_nether ? "nether_travel {\"direction\": \"#{next_dir}\", \"distance\": 64, \"mode\": \"tunnel\"}" : "explore {\"distance\": 64, \"direction\": \"#{next_explore_dir}\"}"
        elsif flags.consecutive_same_rec >= 3 && !(is_night && flags.in_shelter && recommended.starts_with?("wait_or_unstuck "))
          recommended, fallback = apply_stagnation_switch(
            stage: stage,
            recommended: recommended,
            stage_fb: fallback,
            in_nether: in_nether,
            is_night: is_night,
            in_shelter: flags.in_shelter,
            has_stone_or_better_pick: has_stone_or_better_pick,
            s1_done: s1_done,
            iron_deficit: iron_deficit,
            raw_iron: raw_iron,
            exp_dir: exp_dir,
            next_dir: next_dir,
            lava_search_turns: flags.lava_search_turns,
            memory: memory,
            lava_search_blocked: flags.last_lava_search_blocked,
          )
        end

        if !urgent_survival && trapped_underground?(dim, flags.bot_y, stage, recommended)
          next_explore_dir = CARDINALS[((CARDINALS.index(exp_dir) || 0) + 1) % 4]
          recommended = "explore {\"distance\": 32, \"direction\": \"#{exp_dir}\"}"
          fallback = "explore {\"distance\": 32, \"direction\": \"#{next_explore_dir}\"}"
        end

        progress = build_progress(
          stage: stage,
          iron_ingots: iron_ingots,
          raw_iron: raw_iron,
          cobble: cobble,
          portal_lit: flags.portal_lit,
          in_nether: in_nether,
          blaze_rods: blaze_rods,
          ender_pearls: ender_pearls,
          food_count: food_count,
          has_stone_pick: has_stone_or_better_pick,
          has_sword: has_sword,
          has_furnace: has_furnace,
          has_iron_pick: has_iron_pick,
          has_bucket: has_bucket,
          has_flint_and_steel: has_flint_and_steel,
          gravel_broken: flags.gravel_broken,
          obsidian: obsidian,
          water_bucket: water_bucket,
          fortress_found: memory.has?("fortress"),
          spawner_found: memory.has?("spawner"),
          has_shield: has_shield,
        )

        goal_text = "M2 #{stage.short_name} (#{stage.id}). Recommended next step: #{recommended}. Fallback: #{fallback}."

        Evaluation.new(
          stage: stage,
          phase: stage.id,
          progress: progress,
          recommended: recommended,
          fallback: fallback,
          goal_text: goal_text,
          complete_m2: complete_m2,
        )
      end

      private def self.inv_count(inv : Hash(String, Int32), item : String) : Int32
        inv.fetch(item, 0) + inv.fetch("minecraft:#{item}", 0)
      end

      def self.s3_can_build_portal?(flags : Flags, memory : Memory, obsidian : Int32) : Bool
        flags.nearby_lava || memory.has?("lava_pool") || flags.nearby_obsidian || obsidian >= 10
      end

      def self.s3_lava_search_step(
        lava_search_turns : Int32,
        exp_dir : String,
        is_night : Bool,
        in_shelter : Bool = false,
        lava_search_blocked : Bool = false,
      ) : {String, String}
        if lava_search_blocked
          next_dir = CARDINALS[((CARDINALS.index(exp_dir) || 0) + 1) % 4]
          return {"explore {\"distance\": 64, \"direction\": \"#{exp_dir}\"}", "explore {\"distance\": 64, \"direction\": \"#{next_dir}\"}"}
        end

        if is_night || ((lava_search_turns + 1) % 3 == 0)
          fb = if is_night
                 in_shelter ? "wait_or_unstuck {\"ticks\": 200}" : "build_shelter {}"
               else
                 "explore {\"distance\": 64, \"direction\": \"#{exp_dir}\"}"
               end
          {"mine_ore {\"ore\": \"lava_search\", \"count\": 1}", fb}
        else
          {"explore {\"distance\": 64, \"direction\": \"#{exp_dir}\"}", "mine_ore {\"ore\": \"lava_search\", \"count\": 1}"}
        end
      end

      private def self.s3_recommendation(
        flags : Flags,
        memory : Memory,
        obsidian : Int32,
        exp_dir : String,
        is_night : Bool,
        water_bucket : Int32 = 0,
        empty_buckets : Int32 = 0,
      ) : {String, String}
        if water_bucket == 0 && empty_buckets > 0 && obsidian < 10 && !flags.nearby_obsidian && flags.nearby_water
          return {"collect_fluid {\"fluid\": \"water\"}", "explore {\"distance\": 64, \"direction\": \"#{exp_dir}\"}"}
        end

        if s3_can_build_portal?(flags, memory, obsidian)
          fb = if flags.nearby_obsidian
                 "build_portal {\"method\": \"repair\"}"
               else
                 "explore {\"distance\": 64, \"direction\": \"#{exp_dir}\"}"
               end
          {"build_portal {\"method\": \"auto\"}", fb}
        else
          s3_lava_search_step(flags.lava_search_turns, exp_dir, is_night, flags.in_shelter, flags.last_lava_search_blocked)
        end
      end

      private def self.apply_stagnation_switch(
        *,
        stage : Stage,
        recommended : String,
        stage_fb : String,
        in_nether : Bool,
        is_night : Bool,
        in_shelter : Bool,
        has_stone_or_better_pick : Bool,
        s1_done : Bool,
        iron_deficit : Int32,
        raw_iron : Int32,
        exp_dir : String,
        next_dir : String,
        lava_search_turns : Int32 = 0,
        memory : Memory? = nil,
        lava_search_blocked : Bool = false,
      ) : {String, String}
        if in_nether
          return {"nether_travel {\"direction\": \"#{next_dir}\", \"distance\": 64, \"mode\": \"tunnel\"}", stage_fb}
        end

        if stage == Stage::S3Portal
          next_explore_dir = CARDINALS[((CARDINALS.index(exp_dir) || 0) + 1) % 4]
          # When build_portal keeps failing, the lava_pool waypoint is likely
          # unreachable from the cast site.  Clear it so the bot searches for
          # a fresh lava source in a new direction instead of looping.
          if recommended.starts_with?("build_portal ") && memory
            memory.delete("lava_pool")
          end
          if is_night
            return s3_lava_search_step(lava_search_turns, next_explore_dir, true, in_shelter, lava_search_blocked)
          elsif recommended.starts_with?("collect_fluid ")
            return {"explore {\"distance\": 64, \"direction\": \"#{next_explore_dir}\"}", stage_fb}
          elsif recommended.starts_with?("explore ")
            return lava_search_blocked ? {"explore {\"distance\": 64, \"direction\": \"#{next_explore_dir}\"}", stage_fb} : {"mine_ore {\"ore\": \"lava_search\", \"count\": 1}", "explore {\"distance\": 64, \"direction\": \"#{next_explore_dir}\"}"}
          elsif recommended.starts_with?("mine_ore ")
            return {"explore {\"distance\": 64, \"direction\": \"#{next_explore_dir}\"}", "mine_ore {\"ore\": \"lava_search\", \"count\": 1}"}
          else
            return s3_lava_search_step(lava_search_turns, next_explore_dir, false, in_shelter, lava_search_blocked)
          end
        end

        if is_night
          # Mine at night instead of waiting when we still need iron (S1/S2)
          if has_stone_or_better_pick && !s1_done
            need = Math.max(1, iron_deficit - raw_iron)
            return in_shelter ? {"mine_ore {\"ore\": \"iron\", \"count\": #{need}}", "wait_or_unstuck {\"ticks\": 200}"} : {"build_shelter {}", "mine_ore {\"ore\": \"iron\", \"count\": #{need}}"}
          elsif has_stone_or_better_pick && iron_deficit > 0
            need = Math.max(1, iron_deficit - raw_iron)
            return in_shelter ? {"mine_ore {\"ore\": \"iron\", \"count\": #{need}}", "wait_or_unstuck {\"ticks\": 200}"} : {"build_shelter {}", "mine_ore {\"ore\": \"iron\", \"count\": #{need}}"}
          end
          return in_shelter ? {"wait_or_unstuck {\"ticks\": 200}", "wait_or_unstuck {\"ticks\": 100}"} : {"build_shelter {}", "wait_or_unstuck {\"ticks\": 200}"}
        end

        if recommended.starts_with?("explore ") && has_stone_or_better_pick && !s1_done
          need = Math.max(1, iron_deficit - raw_iron)
          return {"mine_ore {\"ore\": \"iron\", \"count\": #{need}}", stage_fb}
        end

        next_explore_dir = CARDINALS[((CARDINALS.index(exp_dir) || 0) + 1) % 4]
        {"explore {\"distance\": 64, \"direction\": \"#{next_explore_dir}\"}", stage_fb}
      end

      private def self.apply_survival_priority(
        *,
        stage : Stage,
        stage_rec : String,
        stage_fb : String,
        inventory : Hash(String, Int32),
        dim : String,
        in_nether : Bool,
        memory : Memory,
        flags : Flags,
        food_count : Int32,
        has_sword : Bool,
        has_stone_or_better_pick : Bool,
        has_pickaxe : Bool,
        raw_iron : Int32,
        iron_deficit : Int32,
        cobble : Int32,
        cur_dir : String,
        exp_dir : String,
        exp_step : String,
        water_bucket : Int32,
        empty_buckets : Int32,
      ) : {String, String, Bool}
        threat_close = !flags.nearest_threat_dist.nil? && flags.nearest_threat_dist.not_nil! <= 6.0
        already_in_cover = flags.in_shelter || flags.last_tool == "retreat"
        is_night = night_overworld?(dim, flags.time_of_day)

        rec = stage_rec
        fb = stage_fb
        urgent_survival = false

        if food_count > 0 &&
           (flags.food_bar <= 8 ||
           (flags.health <= 12.0 && flags.food_bar < 20) ||
           (flags.health <= 10.0 && inv_count(inventory, "golden_apple") > 0)) &&
           !(flags.last_tool == "eat_food" && flags.last_tool_noop)
          rec = "eat_food {}"
          fb = flags.in_shelter ? stage_fb : "retreat {\"to\": \"cover\"}"
          urgent_survival = true
        elsif threat_close && flags.health < 10.0 && !already_in_cover
          rec = "retreat {\"to\": \"cover\"}"
          fb = "wait_or_unstuck {\"ticks\": 40}"
          urgent_survival = true
        elsif is_night
          rec, fb = night_recommendation(
            stage: stage,
            stage_rec: stage_rec,
            in_shelter: flags.in_shelter,
            has_stone_or_better_pick: has_stone_or_better_pick,
            has_pickaxe: has_pickaxe,
            raw_iron: raw_iron,
            iron_deficit: iron_deficit,
            cobble: cobble,
            flags: flags,
            water_bucket: water_bucket,
            empty_buckets: empty_buckets,
            exp_dir: exp_dir,
          )
        elsif flags.death_cause_drowning || flags.death_waypoint_hazardous
          memory.delete("death")
        elsif (death_wp = memory.get("death")) &&
              death_wp.dimension == dim &&
              !flags.death_distance.nil? && flags.death_distance.not_nil! <= 80.0 &&
              !flags.death_age_seconds.nil? && flags.death_age_seconds.not_nil! < 240 &&
              flags.death_recovery_attempts < 2
          rec = "move_to {\"x\": #{death_wp.x}, \"y\": #{death_wp.y}, \"z\": #{death_wp.z}}"
          fb = stage_rec
        elsif !in_nether && flags.health <= 8.0 && food_count == 0
          if flags.nearby_berries
            rec = "gather_blocks {\"name\": \"sweet_berry_bush\", \"count\": 4}"
            fb = stage_rec
          elsif flags.nearby_passive_food && !flags.last_hunt_failed
            rec = "hunt_mobs {\"mob_type\": \"food\", \"count\": 4}"
            fb = stage_rec
          elsif flags.food_bar < 18
            rec = exp_step
            fb = stage_rec
          end
        elsif !in_nether && food_count < 8 && has_sword && flags.nearby_passive_food && !flags.last_hunt_failed && !stage_rec.starts_with?("hunt_mobs ")
          rec = "hunt_mobs {\"mob_type\": \"food\", \"count\": 4}"
          fb = stage_rec
        end

        if !urgent_survival && flags.last_tool_noop && (lt = flags.last_tool) &&
           {"retreat", "build_shelter", "eat_food", "move_to"}.includes?(lt) &&
           rec.starts_with?("#{lt} ")
          if is_night
            rec = "wait_or_unstuck {\"ticks\": 200}"
            fb = "wait_or_unstuck {\"ticks\": 100}"
          elsif !stage_rec.starts_with?("#{lt} ")
            rec = stage_rec
          else
            rec = in_nether ? "nether_travel {\"direction\": \"#{cur_dir}\", \"distance\": 64, \"mode\": \"tunnel\"}" : exp_step
          end
        end

        {rec, fb, urgent_survival}
      end

      private def self.night_recommendation(
        *,
        stage : Stage,
        stage_rec : String,
        in_shelter : Bool,
        has_stone_or_better_pick : Bool,
        has_pickaxe : Bool,
        raw_iron : Int32,
        iron_deficit : Int32,
        cobble : Int32,
        flags : Flags = Flags.new,
        water_bucket : Int32 = 0,
        empty_buckets : Int32 = 0,
        exp_dir : String = "east",
      ) : {String, String}
        if stage == Stage::S1Iron && raw_iron < iron_deficit && has_stone_or_better_pick
          {"mine_ore {\"ore\": \"iron\", \"count\": #{iron_deficit - raw_iron}}", "build_shelter {}"}
        elsif stage_rec.starts_with?("mine_ore {\"ore\": \"coal\"") && has_pickaxe
          {stage_rec, in_shelter ? "wait_or_unstuck {\"ticks\": 200}" : "build_shelter {}"}
        elsif stage == Stage::S3Portal &&
              stage_rec.starts_with?("collect_fluid {\"fluid\": \"water\"") &&
              flags.nearby_water &&
              flags.bot_y <= 65 &&
              water_bucket == 0 &&
              empty_buckets > 0
          # Do not override coastal water collection into futile coastal lava_search.
          {stage_rec, in_shelter ? "wait_or_unstuck {\"ticks\": 200}" : "build_shelter {}"}
        elsif stage == Stage::S3Portal && flags.last_lava_search_blocked
          {"explore {\"distance\": 32, \"direction\": \"#{exp_dir}\"}", in_shelter ? "wait_or_unstuck {\"ticks\": 200}" : "build_shelter {}"}
        elsif stage == Stage::S3Portal && has_stone_or_better_pick
          # At night during portal stage, dig for lava underground instead of waiting.
          {"mine_ore {\"ore\": \"lava_search\", \"count\": 1}", in_shelter ? "wait_or_unstuck {\"ticks\": 200}" : "build_shelter {}"}
        elsif stage == Stage::S3Portal &&
              stage_rec.starts_with?("mine_ore {\"ore\": \"lava_search\"") &&
              has_stone_or_better_pick
          {stage_rec, in_shelter ? "wait_or_unstuck {\"ticks\": 200}" : "build_shelter {}"}
        elsif (stage == Stage::S0BaseKit || stage == Stage::S2Kit) &&
              stage_rec.starts_with?("gather_blocks {\"name\": \"cobblestone\"") &&
              has_pickaxe
          {stage_rec, "build_shelter {}"}
        elsif in_shelter && (stage_rec.starts_with?("craft_item ") || stage_rec.starts_with?("smelt_item "))
          {stage_rec, "wait_or_unstuck {\"ticks\": 200}"}
        elsif !in_shelter
          {"build_shelter {}", "retreat {\"to\": \"cover\"}"}
        elsif in_shelter && has_pickaxe
          if has_stone_or_better_pick && iron_deficit > raw_iron
            {"mine_ore {\"ore\": \"iron\", \"count\": #{iron_deficit - raw_iron}}", "wait_or_unstuck {\"ticks\": 200}"}
          elsif cobble < 32
            needed = Math.min(64, 32 - cobble + 4)
            {"gather_blocks {\"name\": \"cobblestone\", \"count\": #{needed}}", "wait_or_unstuck {\"ticks\": 200}"}
          else
            {"wait_or_unstuck {\"ticks\": 200}", "wait_or_unstuck {\"ticks\": 100}"}
          end
        else
          {"wait_or_unstuck {\"ticks\": 200}", "wait_or_unstuck {\"ticks\": 100}"}
        end
      end

      private def self.craft_or_gather_wood(
        item : String,
        inv : Hash(String, Int32),
        needs_table_wood : Bool = false,
      ) : String
        if Skills::Craft.logs_needed_for(item, 1, inv, needs_table_wood: needs_table_wood) > 0
          "gather_blocks {\"name\": \"log\", \"count\": 4}"
        else
          "craft_item {\"item\": \"#{item}\"}"
        end
      end

      private def self.s0_recommended(
        inv : Hash(String, Int32),
        has_table : Bool,
        has_furnace : Bool,
        has_stone_pick : Bool,
        has_sword : Bool,
      ) : String
        logs = Skills::InventoryMgr.total_logs(inv)
        planks = Skills::InventoryMgr.total_planks(inv)
        cobble = inv_count(inv, "cobblestone")
        has_wood_pick = inv_count(inv, "wooden_pickaxe") > 0

        if !has_table && logs == 0 && planks < 4
          "gather_blocks {\"name\": \"log\", \"count\": 6}"
        elsif !has_table
          craft_or_gather_wood("crafting_table", inv)
        elsif !has_stone_pick && !has_wood_pick && cobble < 3
          craft_or_gather_wood("wooden_pickaxe", inv)
        elsif (!has_stone_pick || !has_sword || !has_furnace) &&
              cobble < (has_stone_pick ? 0 : 3) + (has_sword ? 0 : 2) + (has_furnace ? 0 : 8)
          needed = Math.min(64, (has_stone_pick ? 0 : 3) + (has_sword ? 0 : 2) + (has_furnace ? 0 : 8) - cobble + 4)
          "gather_blocks {\"name\": \"cobblestone\", \"count\": #{needed}}"
        elsif !has_stone_pick
          craft_or_gather_wood("stone_pickaxe", inv)
        elsif !has_sword
          craft_or_gather_wood("stone_sword", inv)
        elsif !has_furnace
          craft_or_gather_wood("furnace", inv)
        else
          "build_shelter {}"
        end
      end

      private def self.s2_recommended(
        inv : Hash(String, Int32),
        has_iron_pick : Bool,
        has_bucket : Bool,
        has_flint_and_steel : Bool,
        has_shield : Bool,
        iron_ingots : Int32,
        flint : Int32,
        cobble : Int32,
        needs_table_wood : Bool = false,
      ) : String
        if !has_iron_pick
          craft_or_gather_wood("iron_pickaxe", inv, needs_table_wood: needs_table_wood)
        elsif !has_bucket
          craft_or_gather_wood("bucket", inv, needs_table_wood: needs_table_wood)
        elsif !has_flint_and_steel && flint == 0
          "gather_blocks {\"name\": \"gravel\", \"count\": 4}"
        elsif !has_flint_and_steel
          craft_or_gather_wood("flint_and_steel", inv, needs_table_wood: needs_table_wood)
        elsif !has_shield && iron_ingots >= 1
          craft_or_gather_wood("shield", inv, needs_table_wood: needs_table_wood)
        elsif cobble < 32
          "gather_blocks {\"name\": \"cobblestone\", \"count\": #{Math.min(64, 32 - cobble + 4)}}"
        else
          "build_portal {\"method\": \"auto\"}"
        end
      end

      private def self.build_progress(
        *,
        stage : Stage,
        iron_ingots : Int32,
        raw_iron : Int32,
        cobble : Int32,
        portal_lit : Bool,
        in_nether : Bool,
        blaze_rods : Int32,
        ender_pearls : Int32,
        food_count : Int32,
        has_stone_pick : Bool,
        has_sword : Bool,
        has_furnace : Bool,
        has_iron_pick : Bool,
        has_bucket : Bool,
        has_flint_and_steel : Bool,
        gravel_broken : Int32,
        obsidian : Int32,
        water_bucket : Int32,
        fortress_found : Bool,
        spawner_found : Bool,
        has_shield : Bool,
      ) : Hash(String, JSON::Any)
        map = {
          "stage"       => JSON::Any.new(stage.short_name),
          "iron_ingot"  => JSON::Any.new(iron_ingots.to_i64),
          "raw_iron"    => JSON::Any.new(raw_iron.to_i64),
          "cobblestone" => JSON::Any.new(cobble.to_i64),
          "portal_lit"  => JSON::Any.new(portal_lit),
          "in_nether"   => JSON::Any.new(in_nether),
          "blaze_rod"   => JSON::Any.new(blaze_rods.to_i64),
          "ender_pearl" => JSON::Any.new(ender_pearls.to_i64),
        }

        case stage
        when Stage::S0BaseKit
          map["food"] = JSON::Any.new(food_count.to_i64)
          map["stone_pickaxe"] = JSON::Any.new(has_stone_pick)
          map["stone_sword"] = JSON::Any.new(has_sword)
          map["furnace"] = JSON::Any.new(has_furnace)
        when Stage::S1Iron, Stage::S2Kit
          map["iron_pickaxe"] = JSON::Any.new(has_iron_pick)
          map["bucket"] = JSON::Any.new(has_bucket)
          map["flint_and_steel"] = JSON::Any.new(has_flint_and_steel)
          map["gravel_broken"] = JSON::Any.new(gravel_broken.to_i64)
        when Stage::S3Portal, Stage::S4Enter
          map["obsidian"] = JSON::Any.new(obsidian.to_i64)
          map["flint_and_steel"] = JSON::Any.new(has_flint_and_steel)
          map["bucket"] = JSON::Any.new(has_bucket)
          map["water_bucket"] = JSON::Any.new(water_bucket.to_i64)
        else
          map["fortress_found"] = JSON::Any.new(fortress_found)
          map["spawner_found"] = JSON::Any.new(spawner_found)
          map["shield"] = JSON::Any.new(has_shield)
          map["food"] = JSON::Any.new(food_count.to_i64)
        end

        map
      end
    end
  end
end
