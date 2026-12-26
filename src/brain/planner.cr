require "json"
require "./snapshot"
require "./client"

module RosegoldDragon
  module Brain
    class ParseError < Exception; end

    struct ToolSpec
      getter name : String
      getter args_desc : String
      getter description : String
      getter milestones : Set(String)

      def initialize(
        @name : String,
        @args_desc : String,
        @description : String,
        @milestones : Set(String),
      )
      end

      def to_prompt_line : String
        "- #{@name} #{@args_desc}: #{@description}"
      end
    end

    struct ToolCall
      include JSON::Serializable

      getter tool : String
      getter args : Hash(String, JSON::Any)
      getter reason : String

      def initialize(
        @tool : String,
        @args : Hash(String, JSON::Any) = {} of String => JSON::Any,
        @reason : String = "",
      )
      end
    end

    class Planner
      M0_M1_M2 = Set{"M0", "M1", "M2"}
      M2_ONLY  = Set{"M2"}

      TOOL_TABLE = [
        ToolSpec.new("move_to", %({"x":num,"y":num,"z":num}), "A* pathfind to coordinates.", M0_M1_M2),
        ToolSpec.new("gather_blocks", %({"name":str,"count":1..64,"max_radius":1..64}), "Mine blocks and collect drops.", M0_M1_M2),
        ToolSpec.new("craft_item", %({"item":str,"count":1..64}), "Craft item with auto intermediates.", M0_M1_M2),
        ToolSpec.new("smelt_item", %({"input":str,"count":1..64,"fuel":str}), "Smelt items in a furnace.", M0_M1_M2),
        ToolSpec.new("hunt_mobs", %({"mob_type":str,"count":1..16,"max_time_s":5..120}), "Hunt mobs and collect drops.", M0_M1_M2),
        ToolSpec.new("eat_food", %({}), "Eat best available food.", M0_M1_M2),
        ToolSpec.new("build_shelter", %({}), "Build enclosed shelter here.", M0_M1_M2),
        ToolSpec.new("explore", %({"distance":4..64,"direction":n|s|e|w|random}), "Explore outward in the overworld.", M0_M1_M2),
        ToolSpec.new("wait_or_unstuck", %({"ticks":1..200}), "Nudge sideways and wait.", M0_M1_M2),
        ToolSpec.new("done", %({}), "End run once goal is met.", M0_M1_M2),
        ToolSpec.new("mine_ore", %({"ore":"iron"|"coal"|"gold"|"diamond","count":1..32}), "Branch-mine ore safely.", M2_ONLY),
        ToolSpec.new("collect_fluid", %({"fluid":"water"|"lava"}), "Fill a bucket from a source.", M2_ONLY),
        ToolSpec.new("build_portal", %({"method":"auto"|"cast"|"mine"|"repair"}), "Build and light a portal.", M2_ONLY),
        ToolSpec.new("enter_portal", %({}), "Enter portal into the Nether.", M2_ONLY),
        ToolSpec.new("nether_travel", %({"direction":"north"|"south"|"east"|"west","distance":16..128,"mode":"tunnel"|"surface"}), "Travel in the Nether.", M2_ONLY),
        ToolSpec.new("fight_blazes", %({"count":1..12,"max_time_s":30..300}), "Fight blazes from cover.", M2_ONLY),
        ToolSpec.new("retreat", %({"to":"cover"|"portal"|"fortress"}), "Retreat to safety waypoint.", M2_ONLY),
      ]

      ALLOWED_TOOLS = Set{
        "move_to",
        "gather_blocks",
        "craft_item",
        "smelt_item",
        "hunt_mobs",
        "eat_food",
        "build_shelter",
        "explore",
        "wait_or_unstuck",
        "done",
      }

      OPTIONAL_ARGS_TOOLS = Set{
        "done",
        "wait_or_unstuck",
        "eat_food",
        "build_shelter",
        "explore",
        "hunt_mobs",
        "build_portal",
        "enter_portal",
        "fight_blazes",
      }

      VALID_DIRECTIONS       = Set{"north", "south", "east", "west", "random"}
      VALID_CARDINALS        = Set{"north", "south", "east", "west"}
      VALID_ORES             = Set{"iron", "coal", "gold", "diamond"}
      VALID_FLUIDS           = Set{"water", "lava"}
      VALID_PORTAL_METHODS   = Set{"auto", "cast", "mine", "repair"}
      VALID_NETHER_MODES     = Set{"tunnel", "surface"}
      VALID_RETREAT_TARGETS  = Set{"cover", "portal", "fortress"}

      MINE_ORE_KEYS      = Set{"ore", "count"}
      COLLECT_FLUID_KEYS = Set{"fluid"}
      BUILD_PORTAL_KEYS  = Set{"method"}
      EMPTY_KEYS         = Set(String).new
      NETHER_TRAVEL_KEYS = Set{"direction", "distance", "mode"}
      FIGHT_BLAZES_KEYS  = Set{"count", "max_time_s"}
      RETREAT_KEYS       = Set{"to"}

      SYSTEM_PROMPT = <<-PROMPT
      You are the planning layer of a Minecraft survival agent powered by Rosegold.
      Choose exactly ONE tool call per turn and reply ONLY with a single JSON object.
      Do not include explanations or markdown outside the JSON object.

      JSON format:
      {"tool": "<tool_name>", "args": {<tool_args>}, "reason": "<short reason>"}

      Allowed tools:
      1. move_to
         args: {"x": <number>, "y": <number>, "z": <number>}
         Pathfinds via 3D A* (avoiding hazards) to the given world coordinates.
      2. gather_blocks
         args: {"name": "<block_name>", "count": <int 1..64>, "max_radius": <optional int 1..64, default 48>}
         Navigates to, mines with best tool, and collects drops. Supports "log"/"any_log" and "cobblestone" (mines stone or staircases down if none on surface).
      3. craft_item
         args: {"item": "<item_name>", "count": <optional int 1..64, default 1>}
         Crafts an item (auto-crafting intermediate planks/sticks and placing/using a crafting_table when needed). Supports "planks", "crafting_table", "wooden_pickaxe", "stone_pickaxe", "stone_sword", "furnace", etc.
      4. smelt_item
         args: {"input": "<item_name>", "count": <optional int 1..64, default 1>, "fuel": <optional string, default "auto">}
         Places or opens a nearby furnace, loads input and fuel, waits for smelting, and withdraws output.
      5. hunt_mobs
         args: {"mob_type": <optional string, default "food">, "count": <optional int 1..16, default 2>, "max_time_s": <optional int 5..120, default 30>}
         Equips best weapon, hunts matching mobs ("food"/"passive"/"any" or specific mob type), and collects dropped loot.
      6. eat_food
         args: {}
         Eats the best available food in inventory to restore hunger and health.
      7. build_shelter
         args: {}
         Builds an enclosed mob-proof shelter around the current position (walls + roof, or digs down and caps overhead).
      8. explore
         args: {"distance": <optional int 4..64, default 24>, "direction": <optional "north"|"south"|"east"|"west"|"random", default "random">}
         Explores outward to find trees, stone, or passive food mobs.
      9. wait_or_unstuck
         args: {"ticks": <optional int 1..200, default 20>}
         Waits briefly or nudges sideways with a jump to clear a stuck position.
      10. done
         args: {}
         Ends the run once the milestone goal is satisfied.

      Rules:
      - Always inspect the snapshot coordinates, health, food, time_of_day, in_shelter, inventory, nearby_blocks, nearby_entities, and recent_outcomes before deciding.
      - Never invent tools or arguments outside the list above.
      - Return strictly valid JSON.
      PROMPT

      M2_PROMPT_HEADER = <<-PROMPT
      You plan for a Minecraft survival bot. Reply with ONE JSON object and nothing else:
      {"tool": "<name>", "args": {...}, "reason": "<under 15 words>"}

      Milestone M2: reach the Nether and collect 6 blaze rods.
      The snapshot has: phase, progress, memory (saved waypoints), pos, dimension, health, food,
      inventory, nearby_blocks, threats, others, recent_outcomes, and goal.

      Rules, in priority order:
      1. health <= 8 or threats within 6 blocks while health <= 12: call retreat {"to":"cover"}, then eat_food.
      2. food <= 8: call eat_food.
      3. Otherwise do the "Recommended next step" in goal.
      4. If the last 2 recent_outcomes for that same tool have ok=false, do the "Fallback" in goal instead.
      5. In the_nether never call explore or build_shelter; use nether_travel and retreat.
      6. Never invent tools, arguments, or coordinates. Use coordinates only from memory, nearby_blocks, or threats.

      Tools:
      PROMPT

      getter milestone : String

      def initialize(@client : Client, @max_retries : Int32 = 2, milestone : String = "M0")
        @milestone = milestone.strip.upcase
      end

      def self.allowed_tools(milestone : String = "M0") : Set(String)
        norm = milestone.strip.upcase
        return ALLOWED_TOOLS if norm == "M0" || norm == "M1"
        TOOL_TABLE.select(&.milestones.includes?(norm)).map(&.name).to_set
      end

      def self.system_prompt(milestone : String = "M0") : String
        norm = milestone.strip.upcase
        return SYSTEM_PROMPT if norm == "M0" || norm == "M1"
        lines = TOOL_TABLE.select(&.milestones.includes?(norm)).map(&.to_prompt_line)
        "#{M2_PROMPT_HEADER}\n#{lines.join("\n")}"
      end

      def self.build_user_message(snapshot : StateSnapshot) : String
        "Current state:\n#{snapshot.to_json}\n\nRespond with one JSON tool call."
      end

      def decide(
        snapshot : StateSnapshot,
        recent_outcomes : Array(ActionOutcome)? = nil,
        goal : String? = nil,
      ) : {ToolCall, CompletionResult}
        messages = [
          ChatMessage.new("system", Planner.system_prompt(@milestone)),
          ChatMessage.new("user", Planner.build_user_message(snapshot)),
        ]

        attempts = 0
        last_error : ParseError? = nil

        while attempts <= @max_retries
          result = @client.complete(messages)
          begin
            tool_call = Planner.parse_tool_call(result.content, milestone: @milestone)
            return {tool_call, result}
          rescue ex : ParseError
            last_error = ex
            attempts += 1
            break if attempts > @max_retries

            messages << ChatMessage.new("assistant", result.content)
            messages << ChatMessage.new(
              "user",
              "Your previous response was invalid: #{ex.message}. Reply ONLY with a valid JSON object matching {\"tool\": ..., \"args\": ..., \"reason\": ...}.",
            )
          end
        end

        raise last_error || ParseError.new("Failed to parse tool call from LLM response")
      end

      def self.parse_tool_call(raw : String, milestone : String = "M0") : ToolCall
        candidate = extract_json_string(raw)
        parsed = begin
          JSON.parse(candidate)
        rescue ex : JSON::ParseException
          raise ParseError.new("Invalid JSON: #{ex.message}")
        end

        obj = parsed.as_h?
        raise ParseError.new("Expected a JSON object at top level") unless obj

        if tool_calls = obj["tool_calls"]?.try(&.as_a?)
          return parse_openai_tool_call(tool_calls, obj, milestone)
        end

        tool_any = obj["tool"]?
        raise ParseError.new("Missing required 'tool' field") unless tool_any
        tool = tool_any.as_s?
        raise ParseError.new("Field 'tool' must be a string") unless tool

        args_hash = extract_args_hash(obj["args"]?, tool)
        reason = extract_reason(obj["reason"]?)

        validate_tool_call(tool, args_hash, reason, milestone)
      end

      private def self.parse_openai_tool_call(
        tool_calls : Array(JSON::Any),
        envelope : Hash(String, JSON::Any),
        milestone : String,
      ) : ToolCall
        raise ParseError.new("Empty 'tool_calls' array") if tool_calls.empty?
        first = tool_calls[0].as_h?
        raise ParseError.new("First item in 'tool_calls' must be an object") unless first

        fn = first["function"]?.try(&.as_h?) || first
        tool = fn["name"]?.try(&.as_s?)
        raise ParseError.new("OpenAI tool_call missing function 'name'") unless tool

        raw_args = fn["arguments"]?
        args_hash = if raw_args.nil?
                      {} of String => JSON::Any
                    elsif str = raw_args.as_s?
                      parsed_args = begin
                        JSON.parse(str)
                      rescue ex : JSON::ParseException
                        raise ParseError.new("Invalid JSON in function arguments: #{ex.message}")
                      end
                      parsed_args.as_h? || raise ParseError.new("Function arguments must decode to a JSON object")
                    elsif h = raw_args.as_h?
                      h
                    else
                      raise ParseError.new("Function arguments must be a JSON string or object")
                    end

        reason = extract_reason(envelope["reason"]? || envelope["content"]?)
        validate_tool_call(tool, args_hash, reason, milestone)
      end

      private def self.extract_args_hash(args_any : JSON::Any?, tool : String) : Hash(String, JSON::Any)
        if args_any.nil?
          if OPTIONAL_ARGS_TOOLS.includes?(tool)
            return {} of String => JSON::Any
          end
          raise ParseError.new("Missing required 'args' object for tool '#{tool}'")
        end

        args_any.as_h? || raise ParseError.new("Field 'args' must be a JSON object")
      end

      private def self.extract_reason(reason_any : JSON::Any?) : String
        return "" if reason_any.nil? || reason_any.raw.nil?
        reason_any.as_s? || ""
      end

      private def self.extract_json_string(raw : String) : String
        trimmed = raw.strip
        raise ParseError.new("Empty response") if trimmed.empty?

        if match = trimmed.match(/```(?:json)?\s*(.*?)\s*```/mi)
          return match[1].strip
        end

        return trimmed if trimmed.starts_with?("{") && trimmed.ends_with?("}")

        first_brace = trimmed.index('{')
        last_brace = trimmed.rindex('}')
        if first_brace && last_brace && last_brace > first_brace
          return trimmed[first_brace..last_brace]
        end

        trimmed
      end

      private def self.validate_tool_call(
        tool : String,
        args : Hash(String, JSON::Any),
        reason : String,
        milestone : String,
      ) : ToolCall
        allowed = allowed_tools(milestone)
        unless allowed.includes?(tool)
          raise ParseError.new("Unknown tool '#{tool}'. Allowed: #{allowed.to_a.sort.join(", ")}")
        end

        normalized = {} of String => JSON::Any

        case tool
        when "move_to"
          ["x", "y", "z"].each do |axis|
            val = extract_finite_number(args[axis]?, axis, "move_to")
            normalized[axis] = JSON::Any.new(val)
          end
        when "gather_blocks"
          name = extract_non_empty_string(args["name"]?, "name", "gather_blocks")
          normalized["name"] = JSON::Any.new(name)

          count = extract_int_in_range(args["count"]?, "count", "gather_blocks", 1_i64..64_i64)
          normalized["count"] = JSON::Any.new(count)

          if radius_any = args["max_radius"]?
            radius = extract_int_in_range(radius_any, "max_radius", "gather_blocks", 1_i64..64_i64)
            normalized["max_radius"] = JSON::Any.new(radius)
          else
            normalized["max_radius"] = JSON::Any.new(48_i64)
          end
        when "craft_item"
          item = extract_non_empty_string(args["item"]?, "item", "craft_item")
          normalized["item"] = JSON::Any.new(item)

          if count_any = args["count"]?
            count = extract_int_in_range(count_any, "count", "craft_item", 1_i64..64_i64)
            normalized["count"] = JSON::Any.new(count)
          else
            normalized["count"] = JSON::Any.new(1_i64)
          end
        when "smelt_item"
          input = extract_non_empty_string(args["input"]?, "input", "smelt_item")
          normalized["input"] = JSON::Any.new(input)

          if count_any = args["count"]?
            count = extract_int_in_range(count_any, "count", "smelt_item", 1_i64..64_i64)
            normalized["count"] = JSON::Any.new(count)
          else
            normalized["count"] = JSON::Any.new(1_i64)
          end

          if fuel_any = args["fuel"]?
            fuel = fuel_any.as_s?
            raise ParseError.new("Tool 'smelt_item' arg 'fuel' must be a string") unless fuel
            normalized["fuel"] = JSON::Any.new(fuel.strip.empty? ? "auto" : fuel.strip)
          else
            normalized["fuel"] = JSON::Any.new("auto")
          end
        when "hunt_mobs"
          if mob_any = args["mob_type"]?
            mob_type = extract_non_empty_string(mob_any, "mob_type", "hunt_mobs")
            normalized["mob_type"] = JSON::Any.new(mob_type)
          else
            normalized["mob_type"] = JSON::Any.new("food")
          end

          if count_any = args["count"]?
            count = extract_int_in_range(count_any, "count", "hunt_mobs", 1_i64..16_i64)
            normalized["count"] = JSON::Any.new(count)
          else
            normalized["count"] = JSON::Any.new(2_i64)
          end

          if time_any = args["max_time_s"]?
            max_time_s = extract_int_in_range(time_any, "max_time_s", "hunt_mobs", 5_i64..120_i64)
            normalized["max_time_s"] = JSON::Any.new(max_time_s)
          else
            normalized["max_time_s"] = JSON::Any.new(30_i64)
          end
        when "explore"
          if dist_any = args["distance"]?
            dist = extract_int_in_range(dist_any, "distance", "explore", 4_i64..64_i64)
            normalized["distance"] = JSON::Any.new(dist)
          else
            normalized["distance"] = JSON::Any.new(24_i64)
          end

          if dir_any = args["direction"]?
            dir = extract_non_empty_string(dir_any, "direction", "explore").downcase
            unless VALID_DIRECTIONS.includes?(dir)
              raise ParseError.new("Tool 'explore' arg 'direction' must be one of #{VALID_DIRECTIONS.to_a.sort.join(", ")}")
            end
            normalized["direction"] = JSON::Any.new(dir)
          else
            normalized["direction"] = JSON::Any.new("random")
          end
        when "wait_or_unstuck"
          if ticks_any = args["ticks"]?
            ticks = extract_int_in_range(ticks_any, "ticks", "wait_or_unstuck", 1_i64..200_i64)
            normalized["ticks"] = JSON::Any.new(ticks)
          else
            normalized["ticks"] = JSON::Any.new(20_i64)
          end
        when "mine_ore"
          reject_unknown_args(args, MINE_ORE_KEYS, "mine_ore")
          ore = extract_enum_string(args["ore"]?, "ore", "mine_ore", VALID_ORES)
          count = extract_int_in_range(args["count"]?, "count", "mine_ore", 1_i64..32_i64)
          normalized["ore"] = JSON::Any.new(ore)
          normalized["count"] = JSON::Any.new(count)
        when "collect_fluid"
          reject_unknown_args(args, COLLECT_FLUID_KEYS, "collect_fluid")
          fluid = extract_enum_string(args["fluid"]?, "fluid", "collect_fluid", VALID_FLUIDS)
          normalized["fluid"] = JSON::Any.new(fluid)
        when "build_portal"
          reject_unknown_args(args, BUILD_PORTAL_KEYS, "build_portal")
          if method_any = args["method"]?
            method = extract_enum_string(method_any, "method", "build_portal", VALID_PORTAL_METHODS)
            normalized["method"] = JSON::Any.new(method)
          else
            normalized["method"] = JSON::Any.new("auto")
          end
        when "enter_portal"
          reject_unknown_args(args, EMPTY_KEYS, "enter_portal")
        when "nether_travel"
          reject_unknown_args(args, NETHER_TRAVEL_KEYS, "nether_travel")
          dir = extract_enum_string(args["direction"]?, "direction", "nether_travel", VALID_CARDINALS)
          normalized["direction"] = JSON::Any.new(dir)

          if dist_any = args["distance"]?
            dist = extract_int_in_range(dist_any, "distance", "nether_travel", 16_i64..128_i64)
            normalized["distance"] = JSON::Any.new(dist)
          else
            normalized["distance"] = JSON::Any.new(64_i64)
          end

          if mode_any = args["mode"]?
            mode = extract_enum_string(mode_any, "mode", "nether_travel", VALID_NETHER_MODES)
            normalized["mode"] = JSON::Any.new(mode)
          else
            normalized["mode"] = JSON::Any.new("tunnel")
          end
        when "fight_blazes"
          reject_unknown_args(args, FIGHT_BLAZES_KEYS, "fight_blazes")
          if count_any = args["count"]?
            count = extract_int_in_range(count_any, "count", "fight_blazes", 1_i64..12_i64)
            normalized["count"] = JSON::Any.new(count)
          else
            normalized["count"] = JSON::Any.new(6_i64)
          end

          if time_any = args["max_time_s"]?
            max_time_s = extract_int_in_range(time_any, "max_time_s", "fight_blazes", 30_i64..300_i64)
            normalized["max_time_s"] = JSON::Any.new(max_time_s)
          else
            normalized["max_time_s"] = JSON::Any.new(120_i64)
          end
        when "retreat"
          reject_unknown_args(args, RETREAT_KEYS, "retreat")
          target = extract_enum_string(args["to"]?, "to", "retreat", VALID_RETREAT_TARGETS)
          normalized["to"] = JSON::Any.new(target)
        when "eat_food", "build_shelter", "done"
          # No required arguments
        end

        ToolCall.new(tool: tool, args: normalized, reason: reason)
      end

      private def self.reject_unknown_args(
        args : Hash(String, JSON::Any),
        allowed : Set(String),
        tool : String,
      ) : Nil
        args.each_key do |key|
          unless allowed.includes?(key)
            raise ParseError.new("Unknown arg '#{key}' for tool '#{tool}'")
          end
        end
      end

      private def self.extract_enum_string(
        val : JSON::Any?,
        field : String,
        tool : String,
        allowed : Set(String),
      ) : String
        str = extract_non_empty_string(val, field, tool).downcase
        unless allowed.includes?(str)
          raise ParseError.new("Tool '#{tool}' arg '#{field}' must be one of #{allowed.to_a.sort.join(", ")}")
        end
        str
      end

      private def self.extract_non_empty_string(val : JSON::Any?, field : String, tool : String) : String
        raise ParseError.new("Tool '#{tool}' missing required string arg '#{field}'") unless val
        str = val.as_s?
        raise ParseError.new("Tool '#{tool}' arg '#{field}' must be a non-empty string") unless str && !str.strip.empty?
        str.strip
      end

      private def self.extract_finite_number(val : JSON::Any?, field : String, tool : String) : Float64
        raise ParseError.new("Tool '#{tool}' missing required numeric arg '#{field}'") unless val
        raw = val.raw
        num = case raw
              when Int64   then raw.to_f64
              when Float64 then raw
              else
                raise ParseError.new("Tool '#{tool}' arg '#{field}' must be a number")
              end
        raise ParseError.new("Tool '#{tool}' arg '#{field}' must be finite") unless num.finite?
        num
      end

      private def self.extract_int_in_range(
        val : JSON::Any?,
        field : String,
        tool : String,
        range : Range(Int64, Int64),
      ) : Int64
        raise ParseError.new("Tool '#{tool}' missing required integer arg '#{field}'") unless val
        raw = val.raw
        unless raw.is_a?(Int64)
          raise ParseError.new("Tool '#{tool}' arg '#{field}' must be an integer")
        end
        unless range.includes?(raw)
          raise ParseError.new("Tool '#{tool}' arg '#{field}' must be in #{range}, got #{raw}")
        end
        raw
      end
    end
  end
end
