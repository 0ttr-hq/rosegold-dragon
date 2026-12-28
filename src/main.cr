require "rosegold/26.1"
require "json"
require "option_parser"
require "uuid"
require "./tool_execution"
require "./telemetry/trace"
require "./nav/world_view"
require "./nav/hazards"
require "./nav/astar"
require "./skills/inventory_mgr"
require "./skills/safety"
require "./nav/executor"
require "./skills/gather"
require "./skills/craft_smelt"
require "./skills/combat"
require "./skills/build"
require "./skills/shield"
require "./skills/fluids"
require "./skills/mining"
require "./skills/portal"
require "./skills/nether"
require "./skills/blaze"
require "./brain/memory"
require "./brain/explore_spiral"
require "./brain/progress_m2"
require "./brain/snapshot"
require "./brain/move_guard"
require "./brain/client"
require "./brain/planner"

module RosegoldDragon
  struct Config
    property server : String = "127.0.0.1:25585"
    property username : String = "RosegoldBot"
    property uuid : String = UUID.random.to_s
    property seed : String? = nil
    property model_url : String = "http://127.0.0.1:10101/inference/v1"
    property model : String = "hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf"
    property api_key : String? = nil
    property milestone : String = "M0"
    property trace_dir : String = "runs/latest"
    property max_turns : Int32 = 20
    property max_minutes : Int32? = nil
    property spectate_port : Int32 = 0

    def host_and_port : {String, Int32}
      if @server.includes?(":")
        host, port_str = @server.split(":", 2)
        {host, port_str.to_i}
      else
        {@server, 25565}
      end
    end
  end

  class Runner
    @m1_completed_time_of_day : Int64? = nil
    @episode_deadline : Time::Instant? = nil
    @death_at : Time::Instant? = nil
    @last_tool_name : String? = nil
    @current_stage : Brain::ProgressM2::Stage? = nil
    @explore_origin : {Float64, Float64}? = nil
    @last_m2_rec_tool : String? = nil
    @last_m2_progress_json : String? = nil
    @last_gather_target : String? = nil

    def initialize(@config : Config)
      @trace = Telemetry::Trace.new(@config.trace_dir)
      @tick_counter = 0_i64
      @move_to_succeeded = false
      @oak_log_gathered_ok = false
      @placed_crafting_table = false
      @placed_furnace = false
      @in_shelter = false
      @explore_step = 0
      @stagnant_rec_count = 0
      @last_hunt_failed = false
      @memory = Brain::Memory.new
      @deaths = 0
      @death_recovery_attempts = 0
      @last_death_drowning = false
      @passed_s0 = false
      @last_tool_noop = false
      @turns_in_stage = 0
      @recent_tool_failures = 0
      @entered_nether = false
      @portal_lit = false
      @gravel_broken = 0
      @nether_dir_index = 0
      @nether_legs_in_dir = 0
      @nearby_obsidian = false
      @nearby_lava = false
      @nearby_water = false
      @nearby_gravel = false
      @lava_search_turns = 0
      @consecutive_gather_out_of_reach = 0
      @lava_build_failures = 0
      @last_lava_search_blocked = false
      @on_fire = false
    end

    def run : Int32
      host, port = @config.host_and_port
      milestone_norm = @config.milestone.strip.upcase
      if mins = @config.max_minutes
        @episode_deadline = Time.instant + mins.minutes
      end

      @trace.log("run_start", {
        milestone:   milestone_norm,
        server:      "#{host}:#{port}",
        username:    @config.username,
        uuid:        @config.uuid,
        seed:        @config.seed,
        model_url:   @config.model_url,
        model:       @config.model,
        max_turns:   @config.max_turns,
        max_minutes: @config.max_minutes,
      })

      client = Rosegold::Client.new(host, port, offline: {uuid: @config.uuid, username: @config.username})
      bot = Rosegold::Bot.new(client)
      spectate : Rosegold::SpectateServer? = nil

      if @config.spectate_port > 0
        spectate = Rosegold::SpectateServer.new("127.0.0.1", @config.spectate_port)
        spectate.attach_client(client)
        spectate.start
      end

      bot.on(Rosegold::Event::Tick) { @tick_counter += 1 }
      bot.on(Rosegold::Event::Died) do |_event|
        @deaths += 1
        @placed_crafting_table = false
        @placed_furnace = false
        @passed_s0 = false
        @death_at = Time.instant
        @death_recovery_attempts = 0
        loc = bot.location.block
        death_pos = Nav::BlockPos.new(loc.x, loc.y, loc.z)
        world = Nav::RosegoldWorldView.new(bot)
        hazardous = Brain::ProgressM2.death_waypoint_hazardous?(world, death_pos)
        drowned = bot.world.eye_in_water?(bot.eyes) || world.water?(death_pos) || world.water?(death_pos.plus(0, 1, 0))
        @last_death_drowning = drowned
        if drowned || hazardous
          @memory.delete("death")
        else
          @memory.set("death", bot.world.name, loc.x, loc.y, loc.z)
        end
      end
      client.on(Rosegold::Clientbound::SetEntityData) do |packet|
        next unless packet.entity_id == client.player.entity_id
        packet.entries.each do |entry|
          if entry.index == 0_u8 && (flags = entry.value).is_a?(UInt8)
            @on_fire = (flags & 0x01_u8) != 0
          end
        end
      end

      begin
        bot.join_game
        bot.wait_ticks(30)

        loc = bot.location
        @trace.log("spawn", {
          username:  @config.username,
          uuid:      @config.uuid,
          dimension: bot.world.name,
          pos:       {x: loc.x.round(2), y: loc.y.round(2), z: loc.z.round(2)},
          health:    bot.health.to_f64.round(2),
          food:      bot.food.to_i32,
        })

        llm_client = Brain::Client.new(
          base_url: @config.model_url,
          model: @config.model,
          api_key: @config.api_key,
        )
        planner = Brain::Planner.new(llm_client, milestone: milestone_norm)

        recent_outcomes = [] of Brain::ActionOutcome
        last_action : String? = nil
        stuck = false
        end_reason = "max_turns_reached"
        turns_completed = 0

        (1..@config.max_turns).each do |turn|
          unless bot.connected?
            end_reason = "disconnected"
            break
          end
          if (dl = @episode_deadline) && Time.instant >= dl
            end_reason = "max_minutes_reached"
            break
          end
          turns_completed = turn

          # Poll reactive safety reflex before every planner turn
          interrupt = Skills::Safety.check_and_react(bot, @trace, on_fire: @on_fire)
          if interrupt != Skills::Safety::InterruptKind::None
            recent_outcomes << Brain::ActionOutcome.new(turn, "safety_interrupt", true, "Triggered #{interrupt}")
            last_action = "safety_interrupt: #{interrupt}"
          end

          refresh_world_flags(bot, milestone_norm)

          eval_m2 : Brain::ProgressM2::Evaluation? = nil
          other_entities = [] of Brain::NearbyEntity
          if milestone_norm == "M2"
            eval_m2 = evaluate_m2(bot)
            @passed_s0 = eval_m2.stage != Brain::ProgressM2::Stage::S0BaseKit
            if @current_stage == eval_m2.stage
              @turns_in_stage += 1
            else
              @current_stage = eval_m2.stage
              @turns_in_stage = 0
            end
            other_entities = collect_m2_other_entities(bot)
            snapshot = Brain::SnapshotBuilder.from_bot_m2(
              bot,
              tick: @tick_counter,
              goal: eval_m2.goal_text,
              phase: eval_m2.phase,
              progress: eval_m2.progress,
              memory: @memory,
              last_action: last_action,
              recent_outcomes: recent_outcomes,
              stuck: stuck,
              in_shelter: @in_shelter,
            ).bounded(2000)

            @trace.log("snapshot", {
              turn:             turn,
              tick:             snapshot.tick,
              estimated_tokens: snapshot.estimated_tokens,
              phase:            snapshot.phase,
              progress:         snapshot.progress,
              memory:           snapshot.memory,
              snapshot:         snapshot,
            })
          else
            goal = current_goal(bot, milestone_norm)
            raw_snapshot = Brain::SnapshotBuilder.from_bot(
              bot,
              tick: @tick_counter,
              goal: goal,
              last_action: last_action,
              recent_outcomes: recent_outcomes,
              stuck: stuck,
              in_shelter: @in_shelter,
            )
            snapshot = raw_snapshot.bounded(2000)

            @trace.log("snapshot", {
              turn:             turn,
              tick:             snapshot.tick,
              estimated_tokens: snapshot.estimated_tokens,
              snapshot:         snapshot,
            })
          end

          tool_call, completion = begin
            planner.decide(snapshot)
          rescue ex : Brain::ParseError | Brain::ClientError
            @trace.log("error", {
              turn:    turn,
              phase:   "planner",
              message: ex.message || ex.class.name,
            })
            recent_outcomes << Brain::ActionOutcome.new(turn, "planner", false, ex.message || "Planner error")
            stuck = true
            next
          end

          @trace.log("llm_response", {
            turn:              turn,
            model:             completion.model,
            latency_ms:        completion.latency_ms,
            prompt_tokens:     completion.prompt_tokens,
            completion_tokens: completion.completion_tokens,
            tool:              tool_call.tool,
            args:              tool_call.args,
            reason:            tool_call.reason,
          })

          exec = execute_tool(
            bot,
            tool_call,
            snapshot: snapshot,
            recommended: eval_m2.try(&.recommended),
            other_entities: other_entities,
          )
          refresh_world_flags(bot, milestone_norm)

          if milestone_norm == "M2"
            @last_tool_name = tool_call.tool
            @last_tool_noop = tool_result_noop?(tool_call.tool, exec)
            if exec.ok
              @recent_tool_failures = 0
            else
              @recent_tool_failures += 1
            end

            if tool_call.tool == "gather_blocks"
              target_name = tool_call.args["name"]?.try(&.as_s?).try(&.lchop("minecraft:").downcase)
              stop_reason = exec.details["stop_reason"]?.try(&.as_s?)
              if !exec.ok && stop_reason == "out_of_reach"
                if target_name == @last_gather_target
                  @consecutive_gather_out_of_reach += 1
                else
                  @last_gather_target = target_name
                  @consecutive_gather_out_of_reach = 1
                end
              else
                @consecutive_gather_out_of_reach = 0
                @last_gather_target = nil
              end
            else
              @consecutive_gather_out_of_reach = 0
              @last_gather_target = nil
            end

            if em = eval_m2
              if em.stage == Brain::ProgressM2::Stage::S3Portal
                if tool_call.tool == "explore" ||
                   (tool_call.tool == "mine_ore" && tool_call.args["ore"]?.try(&.as_s?) == "lava_search")
                  @lava_search_turns += 1
                end
              else
                @lava_search_turns = 0
                @last_lava_search_blocked = false
              end

              progress_json = em.progress.to_json
              rec_tool = em.recommended.split(' ', 2).first?
              if @stagnant_rec_count >= 3 && tool_call.tool == rec_tool
                @stagnant_rec_count = 0
              elsif progress_json == @last_m2_progress_json && tool_call.tool == @last_m2_rec_tool
                @stagnant_rec_count += 1
              else
                @stagnant_rec_count = 0
              end
              @last_m2_progress_json = progress_json
              @last_m2_rec_tool = rec_tool
            end
          end

          last_action = "#{tool_call.tool}: #{exec.summary}"
          stuck = !exec.ok
          recent_outcomes << Brain::ActionOutcome.new(turn, tool_call.tool, exec.ok, exec.summary)

          @trace.log("tool_result", {
            turn:    turn,
            tool:    tool_call.tool,
            args:    tool_call.args,
            ok:      exec.ok,
            summary: exec.summary,
            details: exec.details,
          })

          if exec.done_requested
            end_reason = "llm_done"
            break
          end

          if milestone_norm == "M2"
            if m2_complete?(bot)
              end_reason = "m2_complete"
              break
            end
          elsif milestone_norm == "M1"
            if m1_complete?(bot)
              @m1_completed_time_of_day ||= bot.world.time_of_day
              end_reason = "m1_complete"
              break
            end
          else
            if m0_complete?(bot)
              end_reason = "m0_complete"
              break
            end
          end
        end

        if !bot.connected? && end_reason == "max_turns_reached"
          end_reason = "disconnected"
        end

        refresh_world_flags(bot, milestone_norm)
        m1_stat = m1_status_hash(bot)
        completed = case milestone_norm
                    when "M2" then m2_complete?(bot)
                    when "M1" then m1_complete?(bot)
                    else           m0_complete?(bot)
                    end

        if milestone_norm == "M2"
          eval_final = evaluate_m2(bot)
          @trace.log("run_end", {
            reason:            end_reason,
            turns:             turns_completed,
            milestone:         milestone_norm,
            m0_complete:       m0_complete?(bot),
            m1_complete:       m1_complete?(bot),
            m2_complete:       m2_complete?(bot),
            move_to_succeeded: @move_to_succeeded,
            oak_log_count:     bot.inventory.count("oak_log"),
            m1_status:         m1_stat,
            m2_status:         {
              stage:     eval_final.stage.short_name,
              phase:     eval_final.phase,
              blaze_rod: bot.inventory.count("blaze_rod"),
              dimension: bot.world.name.lchop("minecraft:"),
              alive:     !bot.dead?,
              deaths:    @deaths,
            },
          })
        else
          @trace.log("run_end", {
            reason:            end_reason,
            turns:             turns_completed,
            milestone:         milestone_norm,
            m0_complete:       m0_complete?(bot),
            m1_complete:       m1_complete?(bot),
            move_to_succeeded: @move_to_succeeded,
            oak_log_count:     bot.inventory.count("oak_log"),
            m1_status:         m1_stat,
          })
        end

        completed ? 0 : 1
      rescue ex
        @trace.log("error", {
          turn:    0,
          phase:   "runner",
          message: ex.message || ex.class.name,
        })
        STDERR.puts "Runner failed: #{ex.message}"
        1
      ensure
        spectate.try &.stop
        bot.disconnect("Finished") if bot.connected?
        @trace.close
      end
    end

    private def refresh_world_flags(bot : Rosegold::Bot, milestone : String = "M0") : Nil
      return unless bot.connected?

      feet_vec = bot.location.block
      feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
      @in_shelter = Skills::Build.enclosed_shelter?(Nav::RosegoldWorldView.new(bot), feet)

      if milestone != "M2"
        if bot.inventory.count("crafting_table") > 0 || !bot.find_block("crafting_table", radius: 24).nil?
          @placed_crafting_table = true
        end
        if bot.inventory.count("furnace") > 0 || !bot.find_block("furnace", radius: 24).nil?
          @placed_furnace = true
        end
      end

      return unless milestone == "M2"

      if @memory.has?("death")
        death_wp = @memory.get("death")
        death_hazardous = if death_wp && death_wp.dimension == bot.world.name.lchop("minecraft:")
                            Brain::ProgressM2.death_waypoint_hazardous?(
                              Nav::RosegoldWorldView.new(bot),
                              Nav::BlockPos.new(death_wp.x, death_wp.y, death_wp.z),
                            )
                          else
                            false
                          end
        if @last_death_drowning || death_hazardous || @death_recovery_attempts >= 2 || @death_at.nil? || (Time.instant - @death_at.not_nil!) >= 240.seconds
          @memory.delete("death")
        end
      end

      dim = bot.world.name.lchop("minecraft:")
      if dim == "the_nether"
        @entered_nether = true
        if !@memory.has?("nether_portal")
          if p = bot.find_block("nether_portal", radius: 24)
            @memory.set("nether_portal", bot.world.name, p.position.x, p.position.y, p.position.z)
          else
            @memory.set("nether_portal", bot.world.name, feet_vec.x, feet_vec.y, feet_vec.z)
          end
        end
        Skills::Nether.scan_fortress(bot, memory: @memory, radius: 96)
      else
        if p = bot.find_block("nether_portal", radius: 32)
          @portal_lit = true
          @memory.set("home_portal", bot.world.name, p.position.x, p.position.y, p.position.z)
        end
        Fiber.yield
        @nearby_obsidian = bot.find_blocks("obsidian", radius: 32, limit: 4).size >= 4
        Fiber.yield
        @nearby_gravel = !bot.find_block("gravel", radius: 32).nil?
        Fiber.yield
        lava_sources = Skills::Fluids.find_source_blocks(bot, "lava", radius: 48, limit: 4)
        @nearby_lava = !lava_sources.empty?
        if @nearby_lava && !@memory.has?("lava_pool")
          lv = lava_sources.first
          @memory.set("lava_pool", bot.world.name, lv.x, lv.y, lv.z)
        end
        Fiber.yield
        water_sources = Skills::Fluids.find_source_blocks(bot, "water", radius: 48, limit: 4)
        @nearby_water = !water_sources.empty?
      end
    end

    private def evaluate_m2(bot : Rosegold::Bot) : Brain::ProgressM2::Evaluation
      inv = Skills::InventoryMgr.snapshot_inventory(bot)
      nearby_passive = bot.connected? ? !bot.nearest_entity(max_distance: 64.0) { |e| Skills::Combat.matches_mob_type?(e.type, "food") }.nil? : false
      nearby_berries = bot.connected? ? !bot.find_block("sweet_berry_bush", radius: 32).nil? : false
      nearby_table = bot.connected? ? !bot.find_block("crafting_table", radius: 24).nil? : false
      nearby_furnace = bot.connected? ? !bot.find_block("furnace", radius: 24).nil? : false

      nearest_threat_dist : Float64? = nil
      if bot.connected?
        loc = bot.location
        bot.entities.each do |ent|
          etype = ent.type
          next unless etype
          clean = etype.lchop("minecraft:").downcase
          next unless Brain::SnapshotBuilder::THREAT_ENTITY_TYPES.includes?(clean)
          dist = (ent.position - loc).length
          if nearest_threat_dist.nil? || dist < nearest_threat_dist
            nearest_threat_dist = dist
          end
        end
      end

      death_age_seconds : Int32? = nil
      death_distance : Float64? = nil
      death_waypoint_hazardous = false
      if (death_wp = @memory.get("death")) && death_wp.dimension == bot.world.name.lchop("minecraft:")
        if da = @death_at
          death_age_seconds = (Time.instant - da).total_seconds.to_i32
        end
        loc = bot.location
        dx = death_wp.x + 0.5 - loc.x
        dy = death_wp.y - loc.y
        dz = death_wp.z + 0.5 - loc.z
        death_distance = Math.sqrt(dx * dx + dy * dy + dz * dz)
        death_waypoint_hazardous = Brain::ProgressM2.death_waypoint_hazardous?(
          Nav::RosegoldWorldView.new(bot),
          Nav::BlockPos.new(death_wp.x, death_wp.y, death_wp.z),
        )
      end

      tod = Brain::SnapshotBuilder.compute_time_of_day(bot.world.name, bot.world.time_of_day, @tick_counter)

      flags = Brain::ProgressM2::Flags.new(
        nearby_crafting_table: nearby_table,
        nearby_furnace: nearby_furnace,
        portal_lit: @portal_lit,
        entered_nether: @entered_nether,
        gravel_broken: @gravel_broken,
        nether_dir_index: @nether_dir_index,
        nether_legs_in_dir: @nether_legs_in_dir,
        nearby_obsidian: @nearby_obsidian,
        nearby_lava: @nearby_lava,
        nearby_water: @nearby_water,
        nearby_gravel: @nearby_gravel,
        nearby_passive_food: nearby_passive,
        nearby_berries: nearby_berries,
        last_hunt_failed: @last_hunt_failed,
        offhand_shield: Skills::Shield.has_equipped?(bot),
        health: bot.health.to_f64,
        food_bar: bot.food.to_i32,
        time_of_day: tod,
        in_shelter: @in_shelter,
        nearest_threat_dist: nearest_threat_dist,
        turns_in_stage: @turns_in_stage,
        consecutive_same_rec: @stagnant_rec_count,
        recent_tool_failures: @recent_tool_failures,
        last_tool: @last_tool_name,
        last_tool_noop: @last_tool_noop,
        death_age_seconds: death_age_seconds,
        death_distance: death_distance,
        death_recovery_attempts: @death_recovery_attempts,
        death_cause_drowning: @last_death_drowning,
        death_waypoint_hazardous: death_waypoint_hazardous,
        passed_s0: @passed_s0,
        explore_direction: Brain::ExploreSpiral.step_at(@explore_step).direction,
        lava_search_turns: @lava_search_turns,
        bot_y: bot.location.block.y,
        consecutive_gather_out_of_reach: @consecutive_gather_out_of_reach,
        last_lava_search_blocked: @last_lava_search_blocked,
      )

      Brain::ProgressM2.evaluate(inv, bot.world.name, @memory, flags)
    end

    private def tool_result_noop?(tool : String, exec : ToolExecution) : Bool
      return true if exec.summary.includes?("Already in cover")
      return true if exec.summary.includes?("Already inside an enclosed shelter")
      return true if exec.summary.includes?("Moved 0.0m")
      if tool == "eat_food"
        fb = exec.details["food_before"]?.try(&.as_i)
        fa = exec.details["food_after"]?.try(&.as_i)
        hb = exec.details["health_before"]?.try(&.as_f?)
        ha = exec.details["health_after"]?.try(&.as_f?)
        return true if fb && fa && fb == fa && hb && ha && (hb - ha).abs < 0.01
      end
      false
    end

    private def current_goal(bot : Rosegold::Bot, milestone : String) : String
      if milestone == "M1"
        current_m1_goal(bot)
      else
        current_m0_goal(bot)
      end
    end

    private def current_m0_goal(bot : Rosegold::Bot) : String
      oak_count = bot.inventory.count("oak_log")
      if @move_to_succeeded && oak_count >= 4
        "Milestone M0 requirements are complete (move_to succeeded and oak_log=#{oak_count}). Call done."
      elsif !@move_to_succeeded
        "Step 1 of M0: call move_to to move a few blocks toward a nearby oak_log or open ground. Current oak_log=#{oak_count}."
      else
        "Step 2 of M0: call gather_blocks with name=\"oak_log\" and count=#{Math.max(4, 4 - oak_count)} to collect at least 4 oak_log. Current oak_log=#{oak_count}."
      end
    end

    private def current_m1_goal(bot : Rosegold::Bot) : String
      inv = Skills::InventoryMgr.snapshot_inventory(bot)
      has_stone_pick = inv.fetch("stone_pickaxe", 0) > 0
      has_stone_sword = inv.fetch("stone_sword", 0) > 0
      has_table = @placed_crafting_table || inv.fetch("crafting_table", 0) > 0
      has_furnace = @placed_furnace || inv.fetch("furnace", 0) > 0
      food_count = Skills::InventoryMgr.total_food_count(inv)
      tod = bot.world.time_of_day

      missing = [] of String
      missing << "crafting_table" unless has_table
      missing << "stone_pickaxe" unless has_stone_pick
      missing << "stone_sword" unless has_stone_sword
      missing << "furnace" unless has_furnace
      missing << ">=8 food (have #{food_count})" if food_count < 8
      missing << "enclosed shelter" unless @in_shelter

      if missing.empty? && !bot.dead?
        return "All M1 survival goals complete (time_of_day=#{tod}). Call done."
      end

      if bot.connected?
        nearby_passive = bot.nearest_entity(max_distance: 64.0) { |e| Skills::Combat.matches_mob_type?(e.type, "food") }
        nearby_berries = bot.find_block("sweet_berry_bush", radius: 32)
      else
        nearby_passive = nil
        nearby_berries = nil
      end

      next_step = if !has_table && Skills::InventoryMgr.total_logs(inv) == 0 && Skills::InventoryMgr.total_planks(inv) < 4
                    "gather_blocks name=\"log\" count=6"
                  elsif !has_table
                    "craft_item item=\"crafting_table\""
                  elsif !has_stone_pick && inv.fetch("wooden_pickaxe", 0) == 0 && inv.fetch("cobblestone", 0) < 3
                    if Skills::InventoryMgr.total_logs(inv) == 0 && Skills::InventoryMgr.total_planks(inv) < 3
                      "gather_blocks name=\"log\" count=4"
                    else
                      "craft_item item=\"wooden_pickaxe\""
                    end
                  elsif (!has_stone_pick || !has_stone_sword || !has_furnace) &&
                        inv.fetch("cobblestone", 0) < (has_stone_pick ? 0 : 3) + (has_stone_sword ? 0 : 2) + (has_furnace ? 0 : 8)
                    needed_cobble = (has_stone_pick ? 0 : 3) + (has_stone_sword ? 0 : 2) + (has_furnace ? 0 : 8)
                    "gather_blocks name=\"cobblestone\" count=#{needed_cobble - inv.fetch("cobblestone", 0)}"
                  elsif !has_stone_pick
                    "craft_item item=\"stone_pickaxe\""
                  elsif !has_stone_sword
                    "craft_item item=\"stone_sword\""
                  elsif !has_furnace
                    "craft_item item=\"furnace\""
                  elsif food_count < 8
                    if nearby_berries
                      "gather_blocks name=\"sweet_berry_bush\" count=#{Math.max(2, 8 - food_count)} (sweet berry bush nearby)"
                    elsif nearby_passive && !@last_hunt_failed
                      "hunt_mobs mob_type=\"food\" count=4 (passive food mob detected nearby)"
                    else
                      "explore distance=32 (search new area for passive food animals)"
                    end
                  else
                    "build_shelter"
                  end

      "M1 Survival (time_of_day=#{tod}, missing: #{missing.join(", ")}). Recommended next step: #{next_step}."
    end

    private def m0_complete?(bot : Rosegold::Bot) : Bool
      @move_to_succeeded && @oak_log_gathered_ok && bot.inventory.count("oak_log") >= 4
    end

    private def m2_complete?(bot : Rosegold::Bot) : Bool
      return false if bot.dead?
      in_nether = bot.world.name.lchop("minecraft:") == "the_nether"
      (@entered_nether || in_nether) && bot.inventory.count("blaze_rod") >= 6
    end

    private def m1_status_hash(bot : Rosegold::Bot)
      inv = Skills::InventoryMgr.snapshot_inventory(bot)
      has_stone_pickaxe = inv.fetch("stone_pickaxe", 0) > 0
      has_stone_sword = inv.fetch("stone_sword", 0) > 0
      has_furnace = @placed_furnace || inv.fetch("furnace", 0) > 0
      has_crafting_table = @placed_crafting_table || inv.fetch("crafting_table", 0) > 0
      food_count = Skills::InventoryMgr.total_food_count(inv)

      {
        alive:                 !bot.dead?,
        has_stone_pickaxe:     has_stone_pickaxe,
        has_stone_sword:       has_stone_sword,
        has_furnace:           has_furnace,
        has_crafting_table:    has_crafting_table,
        food_count:            food_count,
        in_shelter:            @in_shelter,
        time_of_day:           bot.world.time_of_day,
        completed_time_of_day: @m1_completed_time_of_day,
      }
    end

    private def m1_complete?(bot : Rosegold::Bot) : Bool
      return false if bot.dead?
      inv = Skills::InventoryMgr.snapshot_inventory(bot)
      has_stone_pickaxe = inv.fetch("stone_pickaxe", 0) > 0
      has_stone_sword = inv.fetch("stone_sword", 0) > 0
      has_furnace = @placed_furnace || inv.fetch("furnace", 0) > 0
      has_crafting_table = @placed_crafting_table || inv.fetch("crafting_table", 0) > 0
      food_count = Skills::InventoryMgr.total_food_count(inv)

      has_stone_pickaxe &&
        has_stone_sword &&
        has_furnace &&
        has_crafting_table &&
        food_count >= 8 &&
        @in_shelter
    end

    private def collect_m2_other_entities(bot : Rosegold::Bot) : Array(Brain::NearbyEntity)
      result = [] of Brain::NearbyEntity
      return result unless bot.connected?

      loc = bot.location
      dim = bot.world.name
      scan_radius = dim.lchop("minecraft:") == "the_nether" ? Brain::SnapshotBuilder::M2_ENTITY_SCAN_RADIUS : Brain::SnapshotBuilder::ENTITY_SCAN_RADIUS
      bot.entities.each do |ent|
        etype = ent.type || "unknown"
        clean = etype.lchop("minecraft:").downcase
        next if Brain::SnapshotBuilder::THREAT_ENTITY_TYPES.includes?(clean)
        dx = ent.position.x - loc.x
        dy = ent.position.y - loc.y
        dz = ent.position.z - loc.z
        dist = Math.sqrt(dx * dx + dy * dy + dz * dz)
        next if dist > scan_radius
        result << Brain::NearbyEntity.new(
          id: ent.id.to_i64,
          type: etype,
          x: ent.position.x.round(2),
          y: ent.position.y.round(2),
          z: ent.position.z.round(2),
          dist: dist.round(2),
        )
      end
      result
    end

    private def execute_tool(
      bot : Rosegold::Bot,
      call : Brain::ToolCall,
      snapshot : Brain::StateSnapshot? = nil,
      recommended : String? = nil,
      other_entities : Array(Brain::NearbyEntity) = [] of Brain::NearbyEntity,
    ) : ToolExecution
      is_m2 = @config.milestone.strip.upcase == "M2"
      case call.tool
      when "move_to"
        x = call.args["x"].as_f
        y = call.args["y"].as_f
        z = call.args["z"].as_f
        if is_m2 && snapshot && recommended
          guard = Brain::MoveGuard.validate(x, y, z, snapshot, recommended, other_entities)
          unless guard.allowed
            return Brain::MoveGuard.reject_execution(x, y, z, guard.reason || "invalid target", recommended)
          end
        end
        exec = execute_move_to(bot, x, y, z)
        if is_m2 && (death_wp = @memory.get("death")) && death_wp.dimension == bot.world.name.lchop("minecraft:")
          dist_to_death = Math.sqrt((x - death_wp.x)**2 + (y - death_wp.y)**2 + (z - death_wp.z)**2)
          # Count arrival (within 4 blocks) OR failure-to-arrive at the death waypoint
          if dist_to_death <= 4.0
            @death_recovery_attempts += 1
            if exec.ok && bot.connected? && !bot.dead?
              10.times do
                break unless bot.connected? && !bot.dead?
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
            if exec.ok || @death_recovery_attempts >= 2
              @memory.delete("death")
            end
          elsif dist_to_death <= 2.0
            # Bot aimed at death spot but arrived slightly off; count it.
            @death_recovery_attempts += 1
            if @death_recovery_attempts >= 2
              @memory.delete("death")
            end
          end
        end
        exec
      when "gather_blocks"
        name = call.args["name"].as_s
        count = call.args["count"].as_i
        max_radius = call.args["max_radius"]?.try(&.as_i) || 48
        is_night = is_m2 && Brain::ProgressM2.night_overworld?(
          bot.world.name,
          Brain::SnapshotBuilder.compute_time_of_day(bot.world.name, bot.world.time_of_day, @tick_counter),
        )
        start_loc = bot.location
        exec = Skills::Gather.run(bot, name, count, max_radius, @trace, seal_staircase: is_night, daytime: !is_night)
        @in_shelter = false if (bot.location - start_loc).length > 3.0
        clean_name = name.lchop("minecraft:")
        if clean_name == "oak_log" && exec.ok
          collected = exec.details["collected"]?.try(&.as_i) || 0
          @oak_log_gathered_ok = true if collected >= 4
        elsif clean_name == "gravel"
          @gravel_broken += exec.details["broken_count"]?.try(&.as_i) || 0
        end
        exec
      when "craft_item"
        item = call.args["item"].as_s
        count = call.args["count"]?.try(&.as_i) || 1
        exec = Skills::Craft.run(bot, item, count, @trace, pickup_station: is_m2)
        if exec.ok && !is_m2
          crafted_name = exec.details["item"]?.try(&.as_s) || item
          @placed_crafting_table = true if crafted_name == "crafting_table" || exec.details["placed_table"]?.try(&.as_bool?) == true
          @placed_furnace = true if crafted_name == "furnace"
        end
        exec
      when "smelt_item"
        input = call.args["input"].as_s
        count = call.args["count"]?.try(&.as_i) || 1
        fuel = call.args["fuel"]?.try(&.as_s) || "auto"
        exec = Skills::Smelt.run(bot, input, count, fuel, @trace, pickup_station: is_m2)
        @placed_furnace = true if !is_m2 && (exec.ok || exec.details["placed_furnace"]?.try(&.as_bool?) == true)
        exec
      when "hunt_mobs"
        mob_type = call.args["mob_type"]?.try(&.as_s) || "food"
        count = call.args["count"]?.try(&.as_i) || 2
        max_time_s = call.args["max_time_s"]?.try(&.as_i) || 30
        exec = Skills::Combat.hunt_mobs(bot, mob_type, count, max_time_s, @trace)
        @last_hunt_failed = !exec.ok
        exec
      when "eat_food"
        Skills::Combat.eat_food(bot, @trace)
      when "build_shelter"
        exec = Skills::Build.build_shelter(bot, @trace)
        @in_shelter = true if exec.ok
        exec
      when "explore"
        distance = call.args["distance"]?.try(&.as_i) || 24
        direction = call.args["direction"]?.try(&.as_s) || "random"
        @last_hunt_failed = false
        @last_lava_search_blocked = false
        is_night = Brain::ProgressM2.night_overworld?(
          bot.world.name,
          Brain::SnapshotBuilder.compute_time_of_day(bot.world.name, bot.world.time_of_day, @tick_counter),
        )
        execute_explore(bot, distance, direction, daytime: !is_night)
      when "wait_or_unstuck"
        ticks = call.args["ticks"]?.try(&.as_i) || 20
        execute_wait_or_unstuck(bot, ticks)
      when "mine_ore"
        ore = call.args["ore"].as_s
        count = call.args["count"].as_i
        is_night = is_m2 && Brain::ProgressM2.night_overworld?(
          bot.world.name,
          Brain::SnapshotBuilder.compute_time_of_day(bot.world.name, bot.world.time_of_day, @tick_counter),
        )
        exec = Skills::Mining.mine_ore(bot, ore, count, trace: @trace, memory: @memory, seal_entrance: is_m2, stay_underground: is_night)
        if ore.lchop("minecraft:").downcase == "lava_search"
          @last_lava_search_blocked = exec.details["blocked_abort"]?.try(&.as_bool?) == true ||
                                     exec.details["reason"]?.try(&.as_s?) == "blocked_by_water_or_terrain"
        end
        exec
      when "collect_fluid"
        fluid = call.args["fluid"].as_s
        Skills::Fluids.collect(bot, fluid, trace: @trace, memory: @memory)
      when "build_portal"
        method = call.args["method"]?.try(&.as_s) || "auto"
        exec = Skills::Portal.build(bot, method: method, memory: @memory, trace: @trace)
        @portal_lit = true if exec.ok && exec.details["portal_lit"]?.try(&.as_bool?) == true
        # When lava collection fails repeatedly at the same spot, clear the
        # waypoint so the ladder switches to lava_search for a new source.
        # A single failure keeps the waypoint so build_portal can re-approach.
        if !exec.ok
          reason = exec.details["reason"]?.try(&.as_s?)
          if reason && reason.starts_with?("lava_collect_failed")
            @lava_build_failures += 1
            if @lava_build_failures >= 3
              @memory.delete("lava_pool")
              @nearby_lava = false
              @lava_build_failures = 0
            end
          end
        else
          @lava_build_failures = 0
        end
        exec
      when "enter_portal"
        exec = Skills::Portal.enter(bot, memory: @memory, trace: @trace)
        if exec.ok && exec.details["dimension"]?.try(&.as_s) == "the_nether"
          @entered_nether = true
        end
        exec
      when "nether_travel"
        direction = call.args["direction"].as_s
        distance = call.args["distance"]?.try(&.as_i) || 64
        mode = call.args["mode"]?.try(&.as_s) || "tunnel"
        exec = Skills::Nether.travel(bot, direction, distance, mode, memory: @memory, trace: @trace)
        if exec.details["found_fortress"]?.try(&.as_bool?) == true
          @nether_legs_in_dir = 0
        else
          @nether_legs_in_dir += 1
          if @nether_legs_in_dir >= 4
            @nether_legs_in_dir = 0
            @nether_dir_index = (@nether_dir_index + 1) % 4
          end
        end
        exec
      when "fight_blazes"
        count = call.args["count"]?.try(&.as_i) || 6
        max_time_s = call.args["max_time_s"]?.try(&.as_i) || 120
        Skills::Blaze.fight(bot, count: count, max_time_s: max_time_s, memory: @memory, trace: @trace)
      when "retreat"
        target = call.args["to"].as_s
        Skills::Nether.retreat(bot, target, memory: @memory, trace: @trace)
      when "done"
        oak_count = bot.inventory.count("oak_log")
        details = {
          "oak_log_count"     => JSON::Any.new(oak_count.to_i64),
          "move_to_succeeded" => JSON::Any.new(@move_to_succeeded),
          "in_shelter"        => JSON::Any.new(@in_shelter),
          "blaze_rod_count"   => JSON::Any.new(bot.inventory.count("blaze_rod").to_i64),
        }
        ToolExecution.new(true, "Agent signaled done (oak_log=#{oak_count})", details, done_requested: true)
      else
        ToolExecution.new(false, "Unsupported tool '#{call.tool}'")
      end
    end

    private def execute_move_to(
      bot : Rosegold::Bot,
      x : Float64,
      y : Float64,
      z : Float64,
      allow_dig : Bool = true,
      allow_bridge : Bool = true,
      allow_pillar : Bool = true,
      max_nodes : Int32 = 4000,
      max_radius : Int32 = 48,
      goal_tolerance : Int32 = 1,
    ) : ToolExecution
      start_pos = bot.location
      target = Rosegold::Vec3d.new(x, y, z)
      goal_block = Nav::BlockPos.new(x.floor.to_i32, y.floor.to_i32, z.floor.to_i32)

      used_astar = false
      recovered = false
      ok = false

      world = Nav::RosegoldWorldView.new(bot)
      start_block = Nav::BlockPos.new(start_pos.block.x, start_pos.block.y, start_pos.block.z)
      profile = Nav::Hazards.profile(bot.world.name)
      options = Nav::PathOptions.new(
        allow_dig: allow_dig,
        allow_bridge: allow_bridge,
        allow_pillar: allow_pillar,
        max_nodes: max_nodes,
        max_radius: max_radius,
        goal_tolerance: goal_tolerance,
        hazard_profile: profile,
      )

      if path = Nav::AStar.find_path(world, start_block, goal_block, options)
        used_astar = true
        ok = Nav::Executor.follow(bot, path, @trace, goal_block, options)
      end

      unless ok || world.water?(goal_block.plus(0, 1, 0))
        ok = Nav::Executor.bounded_move_to(bot, target, stuck_timeout_ticks: 40, max_duration: 8.seconds)
        unless ok
          nudge_unstuck(bot)
          recovered = true
          ok = Nav::Executor.bounded_move_to(bot, target, stuck_timeout_ticks: 40, max_duration: 8.seconds)
          unless ok
            end_check = bot.location
            horiz_dist = Math.hypot(end_check.x - x, end_check.z - z)
            ok = horiz_dist <= 2.5
          end
        end
      end

      end_pos = bot.location
      moved = (end_pos - start_pos).length.round(2)
      @move_to_succeeded = true if ok

      details = {
        "start_pos"      => vec3_json(start_pos),
        "end_pos"        => vec3_json(end_pos),
        "target"         => vec3_json(target),
        "distance_moved" => JSON::Any.new(moved),
        "used_astar"     => JSON::Any.new(used_astar),
        "recovered"      => JSON::Any.new(recovered),
      }
      summary = ok ? "Moved #{moved}m to (#{end_pos.x.round(2)}, #{end_pos.y.round(2)}, #{end_pos.z.round(2)})" : "Stuck moving to (#{x.round(2)}, #{y.round(2)}, #{z.round(2)})"
      ToolExecution.new(ok, summary, details)
    end

    private def execute_explore(
      bot : Rosegold::Bot,
      distance : Int32,
      direction : String,
      daytime : Bool = true,
    ) : ToolExecution
      start_pos = bot.location
      @explore_origin ||= {start_pos.x, start_pos.z}
      origin_x, origin_z = @explore_origin.not_nil!

      used_step = @explore_step
      explicit_delta = Brain::ExploreSpiral.direction_delta(direction)
      resolved_dir, dx, dz = if explicit_delta
                               @explore_step += 1
                               {direction.downcase, explicit_delta[0], explicit_delta[1]}
                             else
                               leg = Brain::ExploreSpiral.step_at(used_step)
                               @explore_step += 1
                               {leg.direction, leg.dx, leg.dz}
                             end

      in_overworld = bot.world.name.lchop("minecraft:") == "overworld"
      ascending_from_underground = in_overworld && start_pos.block.y < 45

      if ascending_from_underground
        ascend_dist = Math.min(distance, 20)
        tx = start_pos.block.x + dx * ascend_dist
        tz = start_pos.block.z + dz * ascend_dist
        ty = Math.min(64, start_pos.block.y + 18)
        nav_radius = Math.max(48, ascend_dist + 16)
        water_blocked = false

        exec = execute_move_to(
          bot,
          tx + 0.5,
          ty.to_f64,
          tz + 0.5,
          allow_dig: true,
          allow_bridge: true,
          allow_pillar: true,
          max_nodes: 8000,
          max_radius: nav_radius,
          goal_tolerance: 2,
        )
        if bot.connected? && !bot.dead? && bot.location.block.y <= start_pos.block.y + 2
          profile = Nav::Hazards.profile(bot.world.name)
          if Skills::Gather.escape_sealed_upward(bot, @trace, profile) &&
             bot.connected? && !bot.dead? && bot.location.block.y < 60
            cur_b = bot.location.block
            next_ty = Math.min(64, cur_b.y + 18)
            exec = execute_move_to(
              bot,
              cur_b.x + dx * 16 + 0.5,
              next_ty.to_f64,
              cur_b.z + dz * 16 + 0.5,
              allow_dig: true,
              allow_bridge: true,
              allow_pillar: true,
              max_nodes: 8000,
              max_radius: nav_radius,
              goal_tolerance: 2,
            )
          end
        end
      else
        tx = start_pos.block.x + dx * distance
        tz = start_pos.block.z + dz * distance
        ty = find_surface_y(bot, tx, start_pos.block.y, tz)
        water_blocked = bot.block_at(Rosegold::Vec3i.new(tx, ty - 1, tz)).try { |b| Nav::WorldView.water_block?(b.name) } || false
        nav_radius = Math.max(48, distance + 16)

        exec = execute_move_to(bot, tx + 0.5, ty.to_f64, tz + 0.5, max_radius: nav_radius)
        if daytime && !exec.ok && (bot.location - start_pos).length < 1.0
          # Retry with full dig/pillar/bridge and larger node budget to leave a sealed spot.
          exec = execute_move_to(
            bot,
            tx + 0.5,
            ty.to_f64,
            tz + 0.5,
            allow_dig: true,
            allow_bridge: true,
            allow_pillar: true,
            max_nodes: 12000,
            max_radius: nav_radius,
            goal_tolerance: 2,
          )
          if !exec.ok && (bot.location - start_pos).length < 1.0
            profile = Nav::Hazards.profile(bot.world.name)
            if Skills::Gather.escape_sealed_upward(bot, @trace, profile)
              exec = execute_move_to(
                bot,
                tx + 0.5,
                ty.to_f64,
                tz + 0.5,
                allow_dig: true,
                allow_bridge: true,
                allow_pillar: true,
                max_nodes: 12000,
                max_radius: nav_radius,
                goal_tolerance: 2,
              )
            end
          end
        end
      end

      end_pos = bot.location
      moved_raw = (end_pos - start_pos).length
      @in_shelter = false if moved_raw > 3.0
      moved = moved_raw.round(2)
      y_gained = end_pos.block.y - start_pos.block.y
      ok = if ascending_from_underground
             exec.ok || y_gained >= 4 || moved_raw >= 6.0
           else
             exec.ok || moved_raw >= Math.min(distance.to_f64 * 0.4, 6.0)
           end

      if water_blocked || !ok
        @explore_step = Brain::ExploreSpiral.next_leg_start(used_step)
      end

      dist_from_origin = Brain::ExploreSpiral.distance_from_origin(end_pos.x, end_pos.z, origin_x, origin_z).round(1)

      details = exec.details.dup
      details["direction"] = JSON::Any.new(direction)
      details["resolved_direction"] = JSON::Any.new(resolved_dir)
      details["requested_distance"] = JSON::Any.new(distance.to_i64)
      details["dist_from_origin"] = JSON::Any.new(dist_from_origin)
      ToolExecution.new(ok, "Explored #{resolved_dir} (#{moved}m moved to #{end_pos.x.round(1)}, #{end_pos.y.round(1)}, #{end_pos.z.round(1)}, #{dist_from_origin}m from origin)", details)
    end

    private def find_surface_y(bot : Rosegold::Bot, x : Int32, approx_y : Int32, z : Int32) : Int32
      world = Nav::RosegoldWorldView.new(bot)
      scan_top = if bot.world.name.lchop("minecraft:") == "overworld" && approx_y < 45
                   Math.max(approx_y + 16, 100)
                 else
                   approx_y + 16
                 end
      high = Math.min(world.max_y - 2, scan_top)
      low = Math.max(world.min_y + 1, approx_y - 16)

      high.downto(low) do |y|
        if world.solid?(x, y - 1, z) && world.passable?(x, y, z) && world.passable?(x, y + 1, z)
          return y unless Nav::Hazards.hazard?(world.block_name(x, y - 1, z))
        end
      end
      approx_y
    end

    private def execute_wait_or_unstuck(bot : Rosegold::Bot, ticks : Int32) : ToolExecution
      nudge_unstuck(bot)
      bot.wait_ticks(ticks) if ticks > 0 && bot.connected?
      pos = bot.location
      details = {
        "ticks" => JSON::Any.new(ticks.to_i64),
        "pos"   => vec3_json(pos),
      }
      ToolExecution.new(true, "Nudged and waited #{ticks} ticks at (#{pos.x.round(2)}, #{pos.y.round(2)}, #{pos.z.round(2)})", details)
    end

    private def nudge_unstuck(bot : Rosegold::Bot) : Nil
      bot.start_jump
      bot.wait_ticks(4) if bot.connected?
      loc = bot.location
      yaw_rad = (bot.yaw.to_f64 + 90.0) * Math::PI / 180.0
      side = Rosegold::Vec3d.new(loc.x - Math.sin(yaw_rad) * 1.5, loc.y, loc.z + Math.cos(yaw_rad) * 1.5)
      begin
        unless Nav::Executor.bounded_move_to(bot, side, stuck_timeout_ticks: 15, max_duration: 3.seconds)
          bot.wait_ticks(4) if bot.connected?
        end
      ensure
        bot.stop_jump if bot.connected?
      end
    end

    private def vec3_json(v : Rosegold::Vec3d) : JSON::Any
      JSON::Any.new({
        "x" => JSON::Any.new(v.x.round(2)),
        "y" => JSON::Any.new(v.y.round(2)),
        "z" => JSON::Any.new(v.z.round(2)),
      })
    end
  end
end

config = RosegoldDragon::Config.new
max_turns_explicit = false

OptionParser.parse do |parser|
  parser.banner = "Usage: rosegold-dragon [options]"

  parser.on("--server HOST:PORT", "Minecraft server address (default: 127.0.0.1:25585)") do |v|
    config.server = v
  end
  parser.on("--username NAME", "Offline player username (default: RosegoldBot)") do |v|
    config.username = v
  end
  parser.on("--uuid UUID", "Offline player UUID (default: random UUID)") do |v|
    config.uuid = v
  end
  parser.on("--seed SEED", "World seed label for telemetry logging") do |v|
    config.seed = v
  end
  parser.on("--model-url URL", "OpenAI-compatible base URL") do |v|
    config.model_url = v
  end
  parser.on("--model MODEL", "Model identifier") do |v|
    config.model = v
  end
  parser.on("--api-key KEY", "Bearer API key (falls back to MAGNITUDE_API_KEY)") do |v|
    config.api_key = v
  end
  parser.on("--milestone NAME", "Target milestone: M0, M1, or M2 (default: M0)") do |v|
    config.milestone = v
  end
  parser.on("--trace-dir DIR", "Directory to write trace.jsonl (default: runs/latest)") do |v|
    config.trace_dir = v
  end
  parser.on("--max-turns N", "Maximum planner turns (default: 20 for M0, 50 for M1, 400 for M2)") do |v|
    config.max_turns = v.to_i
    max_turns_explicit = true
  end
  parser.on("--max-minutes N", "Wall-clock episode limit in minutes (default: 90 for M2)") do |v|
    config.max_minutes = v.to_i
  end
  parser.on("--spectate-port PORT", "Enable SpectateServer on 127.0.0.1:PORT when > 0") do |v|
    config.spectate_port = v.to_i
  end
  parser.on("-h", "--help", "Show this help") do
    puts parser
    exit 0
  end
end

milestone_up = config.milestone.strip.upcase
unless max_turns_explicit
  config.max_turns = case milestone_up
                     when "M1" then 50
                     when "M2" then 400
                     else           20
                     end
end
if config.max_minutes.nil? && milestone_up == "M2"
  config.max_minutes = 90
end

runner = RosegoldDragon::Runner.new(config)
exit runner.run
