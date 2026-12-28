require "file_utils"
require "json"
require "option_parser"

module RosegoldDragon
  module Eval
    module Grade
      STAGE_ORDER = {
        "m2.s0_base_kit" => {0, "S0"},
        "m2.s1_iron"     => {1, "S1"},
        "m2.s2_kit"      => {2, "S2"},
        "m2.s3_portal"   => {3, "S3"},
        "m2.s4_enter"    => {4, "S4"},
        "m2.s5_fortress" => {5, "S5"},
        "m2.s6_rods"     => {6, "S6"},
        "m2.s7_pearls"   => {7, "S7"},
      }

      SHORT_STAGE_ORDER = {
        "S0" => 0,
        "S1" => 1,
        "S2" => 2,
        "S3" => 3,
        "S4" => 4,
        "S5" => 5,
        "S6" => 6,
        "S7" => 7,
      }

      def self.load_trace(path : String) : Array(JSON::Any)
        events = [] of JSON::Any
        return events unless File.file?(path)

        File.each_line(path) do |line|
          stripped = line.strip
          next if stripped.empty?
          begin
            parsed = JSON.parse(stripped)
            events << parsed if parsed.as_h?
          rescue JSON::ParseException
            next
          end
        end
        events
      end

      def self.grade_m2(events : Array(JSON::Any)) : Hash(String, JSON::Any)
        spawn_count = 0
        snapshot_count = 0
        llm_count = 0
        tool_count = 0
        error_count = 0
        max_snapshot_tokens = 0
        all_within_budget = true
        latencies = [] of Float64
        prompt_tokens_total = 0_i64
        completion_tokens_total = 0_i64

        highest_stage_idx = -1
        highest_stage_name = "none"
        stage_first_ticks = {} of String => JSON::Any

        seen_nether = false
        max_blaze_rods = 0_i64
        reached_s6_rods = false
        deaths = 0_i64
        saw_run_end = false
        alive_at_end : Bool? = nil
        last_health : Float64? = nil

        recommended_by_turn = {} of Int64 => String
        ladder_followed = 0_i64
        ladder_total = 0_i64

        record_stage = ->(short_name : String, tick : Int64) do
          idx = SHORT_STAGE_ORDER[short_name]?
          return unless idx
          if idx > highest_stage_idx
            highest_stage_idx = idx
            highest_stage_name = short_name
          end
          unless stage_first_ticks.has_key?(short_name)
            stage_first_ticks[short_name] = JSON::Any.new(tick)
          end
        end

        events.each do |ev|
          etype = ev["event"]?.try(&.as_s?)
          data = ev["data"]?.try(&.as_h?)
          next unless etype && data

          case etype
          when "spawn"
            spawn_count += 1
            dim = data["dimension"]?.try(&.as_s?) || ""
            seen_nether = true if dim.lchop("minecraft:") == "the_nether"
          when "snapshot"
            snapshot_count += 1
            tick = int_field(data, "tick") || 0_i64
            if est = int_field(data, "estimated_tokens")
              max_snapshot_tokens = est.to_i32 if est > max_snapshot_tokens
              all_within_budget = false if est > 2000
            else
              all_within_budget = false
            end

            turn = int_field(data, "turn")
            snap = data["snapshot"]?.try(&.as_h?)

            phase = data["phase"]?.try(&.as_s?) || snap.try(&.["phase"]?).try(&.as_s?)
            if phase && (info = STAGE_ORDER[phase]?)
              record_stage.call(info[1], tick)
            end

            if snap
              dim = (snap["dimension"]?.try(&.as_s?) || "").lchop("minecraft:")
              seen_nether = true if dim == "the_nether"

              if h = float_field(snap, "health")
                last_health = h
              end

              if inv = snap["inventory"]?.try(&.as_h?)
                rods = inv_count(inv, "blaze_rod")
                max_blaze_rods = rods if rods > max_blaze_rods
                if seen_nether && rods >= 6
                  reached_s6_rods = true
                  record_stage.call("S6", tick)
                end
              end

              if turn && (goal = snap["goal"]?.try(&.as_s?))
                if rec = extract_recommended_tool(goal)
                  recommended_by_turn[turn] = rec
                end
              end
            end
          when "llm_response"
            llm_count += 1
            if lat = float_field(data, "latency_ms")
              latencies << lat
            end
            prompt_tokens_total += int_field(data, "prompt_tokens") || 0_i64
            completion_tokens_total += int_field(data, "completion_tokens") || 0_i64

            turn = int_field(data, "turn")
            tool = data["tool"]?.try(&.as_s?)
            if turn && tool && (rec = recommended_by_turn[turn]?)
              ladder_total += 1
              ladder_followed += 1 if tool == rec
            end
          when "tool_result"
            tool_count += 1
          when "error"
            error_count += 1
          when "run_end"
            saw_run_end = true
            if m2 = data["m2_status"]?.try(&.as_h?)
              if dim = m2["dimension"]?.try(&.as_s?)
                seen_nether = true if dim.lchop("minecraft:") == "the_nether"
              end
              if st = m2["stage"]?.try(&.as_s?)
                record_stage.call(st, 0_i64) unless stage_first_ticks.has_key?(st)
              end
              if rods = int_field(m2, "blaze_rod")
                max_blaze_rods = rods if rods > max_blaze_rods
                if seen_nether && rods >= 6
                  reached_s6_rods = true
                  record_stage.call("S6", 0_i64) unless stage_first_ticks.has_key?("S6")
                end
              end
              if alive_any = m2["alive"]?
                alive_val = alive_any.as_bool?
                alive_at_end = alive_val unless alive_val.nil?
              end
              if d = int_field(m2, "deaths")
                deaths = d
              end
            end
          end
        end

        connected = spawn_count > 0
        valid_snapshots = snapshot_count > 0 && all_within_budget
        alive_final = saw_run_end && (alive_at_end.nil? ? (last_health.try { |h| h > 0.0 } || false) : alive_at_end.not_nil!)

        avg_latency_ms = if latencies.empty?
                           0.0
                         else
                           (latencies.sum / latencies.size).round(2)
                         end

        checks = {
          "connected"                   => JSON::Any.new(connected),
          "all_snapshots_within_budget" => JSON::Any.new(valid_snapshots),
          "reached_s6_blaze_rods"       => JSON::Any.new(reached_s6_rods),
          "alive_at_end"                => JSON::Any.new(alive_final),
        }
        passed = connected && valid_snapshots && reached_s6_rods && alive_final

        metrics = {
          "events_total"            => JSON::Any.new(events.size.to_i64),
          "turns"                   => JSON::Any.new(snapshot_count.to_i64),
          "llm_calls"               => JSON::Any.new(llm_count.to_i64),
          "tool_calls"              => JSON::Any.new(tool_count.to_i64),
          "errors"                  => JSON::Any.new(error_count.to_i64),
          "deaths"                  => JSON::Any.new(deaths),
          "max_snapshot_tokens"     => JSON::Any.new(max_snapshot_tokens.to_i64),
          "avg_llm_latency_ms"      => JSON::Any.new(avg_latency_ms),
          "prompt_tokens_total"     => JSON::Any.new(prompt_tokens_total),
          "completion_tokens_total" => JSON::Any.new(completion_tokens_total),
          "highest_stage"           => JSON::Any.new(highest_stage_name),
          "stage_first_ticks"       => JSON::Any.new(stage_first_ticks),
          "max_blaze_rods"          => JSON::Any.new(max_blaze_rods),
          "ladder_followed"         => JSON::Any.new(ladder_followed),
          "ladder_total"            => JSON::Any.new(ladder_total),
        }

        {
          "passed"    => JSON::Any.new(passed),
          "milestone" => JSON::Any.new("M2"),
          "checks"    => JSON::Any.new(checks),
          "metrics"   => JSON::Any.new(metrics),
        }
      end

      def self.run_cli(args : Array(String)) : Int32
        trace_path : String? = nil
        out_path : String? = nil
        milestone = "M2"
        show_help = false

        OptionParser.parse(args) do |parser|
          parser.banner = "Usage: rosegold-dragon-grade --trace PATH [--out PATH] [--milestone M2]"

          parser.on("--trace PATH", "Path to trace.jsonl") do |v|
            trace_path = v
          end
          parser.on("--out PATH", "Optional path to write scorecard JSON") do |v|
            out_path = v
          end
          parser.on("--milestone NAME", "Milestone to grade (default: M2)") do |v|
            milestone = v
          end
          parser.on("-h", "--help", "Show this help") do
            puts parser
            show_help = true
          end
        end

        return 0 if show_help

        unless trace_path
          STDERR.puts "Error: --trace PATH is required"
          return 2
        end

        unless milestone.strip.upcase == "M2"
          STDERR.puts "Error: rosegold-dragon-grade only supports M2 (got '#{milestone}')"
          return 2
        end

        events = load_trace(trace_path.not_nil!)
        score = grade_m2(events)
        rendered = JSON::Any.new(score).to_pretty_json

        if dest = out_path
          parent = File.dirname(dest)
          FileUtils.mkdir_p(parent) unless parent == "."
          File.write(dest, rendered + "\n")
        end

        puts rendered
        score["passed"].as_bool ? 0 : 1
      end

      private def self.inv_count(inv : Hash(String, JSON::Any), item : String) : Int64
        total = 0_i64
        inv.each do |k, v|
          if k.lchop("minecraft:") == item
            if val = v.as_i64?
              total += val if val > 0
            end
          end
        end
        total
      end

      private def self.int_field(hash : Hash(String, JSON::Any), key : String) : Int64?
        hash[key]?.try(&.as_i64?)
      end

      private def self.float_field(hash : Hash(String, JSON::Any), key : String) : Float64?
        val = hash[key]?
        return nil unless val
        val.as_f? || val.as_i64?.try(&.to_f64)
      end

      private def self.extract_recommended_tool(goal : String) : String?
        if match = goal.match(/Recommended next step:\s*([a-z_]+)/i)
          match[1].downcase
        end
      end
    end
  end
end

{% unless @top_level.has_constant?("Spec") %}
  exit RosegoldDragon::Eval::Grade.run_cli(ARGV)
{% end %}
