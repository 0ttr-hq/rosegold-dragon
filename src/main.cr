require "rosegold/26.1"
require "json"
require "option_parser"
require "uuid"
require "./telemetry/trace"
require "./brain/snapshot"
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

  struct ToolExecution
    getter ok : Bool
    getter summary : String
    getter details : Hash(String, JSON::Any)
    getter done_requested : Bool

    def initialize(
      @ok : Bool,
      @summary : String,
      @details : Hash(String, JSON::Any) = {} of String => JSON::Any,
      @done_requested : Bool = false,
    )
    end
  end

  class Runner
    M0_GOAL             = "Move to a nearby position with move_to, then gather at least 4 oak_log blocks with gather_blocks, and call done once both succeed."
    LEAF_BLOCK_SUFFIXES = ["_leaves"]

    def initialize(@config : Config)
      @trace = Telemetry::Trace.new(@config.trace_dir)
      @tick_counter = 0_i64
      @move_to_succeeded = false
      @oak_log_gathered_ok = false
    end

    def run : Int32
      host, port = @config.host_and_port
      @trace.log("run_start", {
        milestone: @config.milestone,
        server:    "#{host}:#{port}",
        username:  @config.username,
        uuid:      @config.uuid,
        seed:      @config.seed,
        model_url: @config.model_url,
        model:     @config.model,
        max_turns: @config.max_turns,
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
        planner = Brain::Planner.new(llm_client)

        recent_outcomes = [] of Brain::ActionOutcome
        last_action : String? = nil
        stuck = false
        end_reason = "max_turns_reached"
        turns_completed = 0

        (1..@config.max_turns).each do |turn|
          break unless bot.connected?
          turns_completed = turn

          goal = current_goal(bot)
          raw_snapshot = Brain::SnapshotBuilder.from_bot(
            bot,
            tick: @tick_counter,
            goal: goal,
            last_action: last_action,
            recent_outcomes: recent_outcomes,
            stuck: stuck,
          )
          snapshot = raw_snapshot.bounded(2000)

          @trace.log("snapshot", {
            turn:             turn,
            tick:             snapshot.tick,
            estimated_tokens: snapshot.estimated_tokens,
            snapshot:         snapshot,
          })

          tool_call, completion = begin
            planner.decide(snapshot, recent_outcomes.last(5), goal)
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

          exec = execute_tool(bot, tool_call)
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

          if m0_complete?(bot)
            end_reason = "m0_complete"
            break
          end
        end

        @trace.log("run_end", {
          reason:            end_reason,
          turns:             turns_completed,
          m0_complete:       m0_complete?(bot),
          move_to_succeeded: @move_to_succeeded,
          oak_log_count:     bot.inventory.count("oak_log"),
        })

        m0_complete?(bot) ? 0 : 1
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

    private def current_goal(bot : Rosegold::Bot) : String
      oak_count = bot.inventory.count("oak_log")
      if @move_to_succeeded && oak_count >= 4
        "Milestone M0 requirements are complete (move_to succeeded and oak_log=#{oak_count}). Call done."
      elsif !@move_to_succeeded
        "Step 1 of M0: call move_to to move a few blocks toward a nearby oak_log or open ground. Current oak_log=#{oak_count}."
      else
        "Step 2 of M0: call gather_blocks with name=\"oak_log\" and count=#{Math.max(4, 4 - oak_count)} to collect at least 4 oak_log. Current oak_log=#{oak_count}."
      end
    end

    private def m0_complete?(bot : Rosegold::Bot) : Bool
      @move_to_succeeded && @oak_log_gathered_ok && bot.inventory.count("oak_log") >= 4
    end

    private def execute_tool(bot : Rosegold::Bot, call : Brain::ToolCall) : ToolExecution
      case call.tool
      when "move_to"
        x = call.args["x"].as_f
        y = call.args["y"].as_f
        z = call.args["z"].as_f
        execute_move_to(bot, x, y, z)
      when "gather_blocks"
        name = call.args["name"].as_s
        count = call.args["count"].as_i
        max_radius = call.args["max_radius"]?.try(&.as_i) || 48
        execute_gather_blocks(bot, name, count, max_radius)
      when "wait_or_unstuck"
        ticks = call.args["ticks"]?.try(&.as_i) || 20
        execute_wait_or_unstuck(bot, ticks)
      when "done"
        oak_count = bot.inventory.count("oak_log")
        details = {
          "oak_log_count"     => JSON::Any.new(oak_count.to_i64),
          "move_to_succeeded" => JSON::Any.new(@move_to_succeeded),
        }
        ToolExecution.new(true, "Agent signaled done (oak_log=#{oak_count})", details, done_requested: true)
      else
        ToolExecution.new(false, "Unsupported tool '#{call.tool}'")
      end
    end

    private def execute_move_to(bot : Rosegold::Bot, x : Float64, y : Float64, z : Float64) : ToolExecution
      start_pos = bot.location
      target = Rosegold::Vec3d.new(x, y, z)
      recovered = false
      ok = false

      begin
        bot.move_to(target, stuck_timeout_ticks: 40)
        ok = true
      rescue Rosegold::Physics::MovementStuck
        nudge_unstuck(bot)
        recovered = true
        begin
          bot.move_to(target, stuck_timeout_ticks: 40)
          ok = true
        rescue Rosegold::Physics::MovementStuck
          end_check = bot.location
          horiz_dist = Math.hypot(end_check.x - x, end_check.z - z)
          ok = horiz_dist <= 2.5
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
        "recovered"      => JSON::Any.new(recovered),
      }
      summary = ok ? "Moved #{moved}m to (#{end_pos.x.round(2)}, #{end_pos.y.round(2)}, #{end_pos.z.round(2)})" : "Stuck moving to (#{x.round(2)}, #{y.round(2)}, #{z.round(2)})"
      ToolExecution.new(ok, summary, details)
    end

    private def execute_gather_blocks(
      bot : Rosegold::Bot,
      name : String,
      count : Int32,
      max_radius : Int32,
    ) : ToolExecution
      block_name = name.lchop("minecraft:")
      inv_before = bot.inventory.count(block_name)
      target_total = inv_before + count
      broken_count = 0
      attempts = 0
      max_attempts = Math.max(count * 4, 12)

      while bot.connected? && bot.inventory.count(block_name) < target_total && attempts < max_attempts
        attempts += 1
        candidates = bot.find_blocks(block_name, radius: max_radius, limit: 24)
        break if candidates.empty?

        loc = bot.location
        candidates.sort_by! do |snap|
          dy = (snap.position.y - loc.y.floor).abs
          horiz = Math.hypot((snap.position.x + 0.5) - loc.x, (snap.position.z + 0.5) - loc.z)
          reachable_tier = dy <= 3 ? 0 : 1
          {reachable_tier, horiz + dy * 2.0, snap.position.y}
        end

        target = candidates.first.position
        approached = approach_block(bot, target)
        unless approached
          clear_obstructing_leaves(bot)
          approached = approach_block(bot, target)
        end

        next unless approached

        if mine_block_confirmed(bot, target, block_name)
          broken_count += 1
          collect_drop(bot, target, block_name, target_total)
        else
          clear_obstructing_leaves(bot)
        end
      end

      inv_after = bot.inventory.count(block_name)
      collected = inv_after - inv_before
      ok = collected >= count

      if block_name == "oak_log" && ok && collected >= 4
        @oak_log_gathered_ok = true
      end

      details = {
        "block_name"       => JSON::Any.new(block_name),
        "requested"        => JSON::Any.new(count.to_i64),
        "collected"        => JSON::Any.new(collected.to_i64),
        "broken_count"     => JSON::Any.new(broken_count.to_i64),
        "inventory_before" => JSON::Any.new(inv_before.to_i64),
        "inventory_after"  => JSON::Any.new(inv_after.to_i64),
        "attempts"         => JSON::Any.new(attempts.to_i64),
      }
      summary = "Gathered #{collected}/#{count} #{block_name} (broken=#{broken_count}, total=#{inv_after})"
      ToolExecution.new(ok, summary, details)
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

    private def approach_block(bot : Rosegold::Bot, target : Rosegold::Vec3i) : Bool
      center = target.centered_3d

      3.times do
        loc = bot.location
        eye_dist = (center - bot.eyes).length
        return true if eye_dist <= 4.0

        dx = loc.x - (target.x + 0.5)
        dz = loc.z - (target.z + 0.5)
        horiz = Math.hypot(dx, dz)

        goal = if horiz > 2.2
                 scale = 2.0 / horiz
                 Rosegold::Vec3d.new(target.x + 0.5 + dx * scale, loc.y, target.z + 0.5 + dz * scale)
               else
                 target.centered_floor.with_y(loc.y)
               end

        begin
          bot.move_to(goal, stuck_timeout_ticks: 30)
        rescue Rosegold::Physics::MovementStuck
          clear_obstructing_leaves(bot)
          nudge_unstuck(bot)
        end

        return true if (center - bot.eyes).length <= 4.2
      end

      (center - bot.eyes).length <= 4.5
    end

    private def mine_block_confirmed(bot : Rosegold::Bot, target : Rosegold::Vec3i, expected_name : String) : Bool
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

    private def collect_drop(bot : Rosegold::Bot, target : Rosegold::Vec3i, block_name : String, target_total : Int32) : Nil
      begin
        bot.move_to(target.centered_floor.with_y(bot.location.y), stuck_timeout_ticks: 20)
      rescue Rosegold::Physics::MovementStuck
        # Continue to item scan
      end

      15.times do
        break unless bot.connected?
        break if bot.inventory.count(block_name) >= target_total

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

    private def clear_obstructing_leaves(bot : Rosegold::Bot) : Nil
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

    private def nudge_unstuck(bot : Rosegold::Bot) : Nil
      bot.start_jump
      bot.wait_ticks(4)
      loc = bot.location
      yaw_rad = (bot.yaw.to_f64 + 90.0) * Math::PI / 180.0
      side = Rosegold::Vec3d.new(loc.x - Math.sin(yaw_rad) * 1.5, loc.y, loc.z + Math.cos(yaw_rad) * 1.5)
      begin
        bot.move_to(side, stuck_timeout_ticks: 15)
      rescue Rosegold::Physics::MovementStuck
        bot.wait_ticks(4)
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
  parser.on("--milestone NAME", "Target milestone (default: M0)") do |v|
    config.milestone = v
  end
  parser.on("--trace-dir DIR", "Directory to write trace.jsonl (default: runs/latest)") do |v|
    config.trace_dir = v
  end
  parser.on("--max-turns N", "Maximum planner turns (default: 20)") do |v|
    config.max_turns = v.to_i
  end
  parser.on("--spectate-port PORT", "Enable SpectateServer on 127.0.0.1:PORT when > 0") do |v|
    config.spectate_port = v.to_i
  end
  parser.on("-h", "--help", "Show this help") do
    puts parser
    exit 0
  end
end

runner = RosegoldDragon::Runner.new(config)
exit runner.run
