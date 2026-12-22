require "json"
require "./snapshot"
require "./client"

module RosegoldDragon
  module Brain
    class ParseError < Exception; end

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
      ALLOWED_TOOLS = Set{"move_to", "gather_blocks", "wait_or_unstuck", "done"}

      SYSTEM_PROMPT = <<-PROMPT
      You are the planning layer of a Minecraft survival agent powered by Rosegold.
      Choose exactly ONE tool call per turn and reply ONLY with a single JSON object.
      Do not include explanations or markdown outside the JSON object.

      JSON format:
      {"tool": "<tool_name>", "args": {<tool_args>}, "reason": "<short reason>"}

      Allowed tools:
      1. move_to
         args: {"x": <number>, "y": <number>, "z": <number>}
         Moves toward the given world coordinates. Pick a reachable position near the player or near a target resource.
      2. gather_blocks
         args: {"name": "<block_name>", "count": <int 1..64>, "max_radius": <optional int 1..64, default 48>}
         Finds, walks to, mines, and collects drops for the named block (for example "oak_log").
      3. wait_or_unstuck
         args: {"ticks": <optional int 1..200, default 20>}
         Waits briefly or nudges sideways with a jump to clear a stuck position.
      4. done
         args: {}
         Ends the run once the milestone goal is satisfied.

      Rules:
      - Always inspect the snapshot coordinates, inventory, nearby_blocks, and recent_outcomes before deciding.
      - Never invent tools or arguments outside the list above.
      - Return strictly valid JSON.
      PROMPT

      def initialize(@client : Client, @max_retries : Int32 = 2)
      end

      def decide(
        snapshot : StateSnapshot,
        recent_outcomes : Array(ActionOutcome),
        goal : String,
      ) : {ToolCall, CompletionResult}
        user_payload = JSON.build do |json|
          json.object do
            json.field "goal", goal
            json.field "snapshot", snapshot
            json.field "recent_outcomes", recent_outcomes
          end
        end

        messages = [
          ChatMessage.new("system", SYSTEM_PROMPT),
          ChatMessage.new("user", "Current state:\n#{user_payload}\n\nRespond with one JSON tool call."),
        ]

        attempts = 0
        last_error : ParseError? = nil

        while attempts <= @max_retries
          result = @client.complete(messages)
          begin
            tool_call = Planner.parse_tool_call(result.content)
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

      def self.parse_tool_call(raw : String) : ToolCall
        candidate = extract_json_string(raw)
        parsed = begin
          JSON.parse(candidate)
        rescue ex : JSON::ParseException
          raise ParseError.new("Invalid JSON: #{ex.message}")
        end

        obj = parsed.as_h?
        raise ParseError.new("Expected a JSON object at top level") unless obj

        if tool_calls = obj["tool_calls"]?.try(&.as_a?)
          return parse_openai_tool_call(tool_calls, obj)
        end

        tool_any = obj["tool"]?
        raise ParseError.new("Missing required 'tool' field") unless tool_any
        tool = tool_any.as_s?
        raise ParseError.new("Field 'tool' must be a string") unless tool

        args_hash = extract_args_hash(obj["args"]?, tool)
        reason = extract_reason(obj["reason"]?)

        validate_tool_call(tool, args_hash, reason)
      end

      private def self.parse_openai_tool_call(
        tool_calls : Array(JSON::Any),
        envelope : Hash(String, JSON::Any),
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
        validate_tool_call(tool, args_hash, reason)
      end

      private def self.extract_args_hash(args_any : JSON::Any?, tool : String) : Hash(String, JSON::Any)
        if args_any.nil?
          if tool == "done" || tool == "wait_or_unstuck"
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
      ) : ToolCall
        unless ALLOWED_TOOLS.includes?(tool)
          raise ParseError.new("Unknown tool '#{tool}'. Allowed: #{ALLOWED_TOOLS.to_a.sort.join(", ")}")
        end

        normalized = {} of String => JSON::Any

        case tool
        when "move_to"
          ["x", "y", "z"].each do |axis|
            val = extract_finite_number(args[axis]?, axis, "move_to")
            normalized[axis] = JSON::Any.new(val)
          end
        when "gather_blocks"
          name_any = args["name"]?
          raise ParseError.new("Tool 'gather_blocks' missing required string arg 'name'") unless name_any
          name = name_any.as_s?
          raise ParseError.new("Tool 'gather_blocks' arg 'name' must be a non-empty string") unless name && !name.strip.empty?
          normalized["name"] = JSON::Any.new(name.strip)

          count = extract_int_in_range(args["count"]?, "count", "gather_blocks", 1_i64..64_i64)
          normalized["count"] = JSON::Any.new(count)

          if radius_any = args["max_radius"]?
            radius = extract_int_in_range(radius_any, "max_radius", "gather_blocks", 1_i64..64_i64)
            normalized["max_radius"] = JSON::Any.new(radius)
          else
            normalized["max_radius"] = JSON::Any.new(48_i64)
          end
        when "wait_or_unstuck"
          if ticks_any = args["ticks"]?
            ticks = extract_int_in_range(ticks_any, "ticks", "wait_or_unstuck", 1_i64..200_i64)
            normalized["ticks"] = JSON::Any.new(ticks)
          else
            normalized["ticks"] = JSON::Any.new(20_i64)
          end
        when "done"
          # No required arguments
        end

        ToolCall.new(tool: tool, args: normalized, reason: reason)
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
