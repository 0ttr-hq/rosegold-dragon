require "../spec_helper"

describe RosegoldDragon::Brain::Planner do
  describe ".parse_tool_call" do
    it "parses a valid move_to payload" do
      raw = %({"tool": "move_to", "args": {"x": 12.5, "y": 64, "z": -8.25}, "reason": "Approach trees"})
      call = RosegoldDragon::Brain::Planner.parse_tool_call(raw)

      call.tool.should eq("move_to")
      call.args["x"].as_f.should eq(12.5)
      call.args["y"].as_f.should eq(64.0)
      call.args["z"].as_f.should eq(-8.25)
      call.reason.should eq("Approach trees")
    end

    it "parses a valid gather_blocks payload and applies default max_radius" do
      raw = %({"tool": "gather_blocks", "args": {"name": "oak_log", "count": 4}, "reason": "Need wood"})
      call = RosegoldDragon::Brain::Planner.parse_tool_call(raw)

      call.tool.should eq("gather_blocks")
      call.args["name"].as_s.should eq("oak_log")
      call.args["count"].as_i.should eq(4)
      call.args["max_radius"].as_i.should eq(48)
      call.reason.should eq("Need wood")
    end

    it "parses a valid gather_blocks payload with explicit max_radius" do
      raw = %({"tool": "gather_blocks", "args": {"name": "oak_log", "count": 6, "max_radius": 32}, "reason": "Close trees"})
      call = RosegoldDragon::Brain::Planner.parse_tool_call(raw)

      call.args["max_radius"].as_i.should eq(32)
    end

    it "parses wait_or_unstuck with default and explicit ticks" do
      default_call = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "wait_or_unstuck", "args": {}, "reason": "Pause"}))
      default_call.tool.should eq("wait_or_unstuck")
      default_call.args["ticks"].as_i.should eq(20)

      explicit_call = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "wait_or_unstuck", "args": {"ticks": 40}, "reason": "Unstick"}))
      explicit_call.args["ticks"].as_i.should eq(40)
    end

    it "parses done with or without args" do
      with_args = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "done", "args": {}, "reason": "Goal reached"}))
      with_args.tool.should eq("done")
      with_args.reason.should eq("Goal reached")

      without_args = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "done", "reason": "Complete"}))
      without_args.tool.should eq("done")
      without_args.args.should be_empty
    end

    it "parses markdown-fenced JSON payloads" do
      raw = <<-TEXT
      Here is the next action:
      ```json
      {"tool": "gather_blocks", "args": {"name": "oak_log", "count": 4}, "reason": "Collect logs"}
      ```
      TEXT

      call = RosegoldDragon::Brain::Planner.parse_tool_call(raw)
      call.tool.should eq("gather_blocks")
      call.args["name"].as_s.should eq("oak_log")
      call.args["count"].as_i.should eq(4)
    end

    it "parses OpenAI tool_calls envelope format" do
      raw = %({"tool_calls": [{"id": "call_1", "type": "function", "function": {"name": "move_to", "arguments": "{\\"x\\": 5, \\"y\\": 65, \\"z\\": 10}"}}]})
      call = RosegoldDragon::Brain::Planner.parse_tool_call(raw)

      call.tool.should eq("move_to")
      call.args["x"].as_f.should eq(5.0)
      call.args["y"].as_f.should eq(65.0)
      call.args["z"].as_f.should eq(10.0)
    end

    it "rejects unknown tool names" do
      expect_raises(RosegoldDragon::Brain::ParseError, /Unknown tool/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "teleport_hack", "args": {}, "reason": "Nope"}))
      end
    end

    it "rejects move_to when z is missing" do
      expect_raises(RosegoldDragon::Brain::ParseError, /missing required numeric arg 'z'/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "move_to", "args": {"x": 1, "y": 64}, "reason": "Incomplete"}))
      end
    end

    it "rejects move_to with non-numeric coordinates" do
      expect_raises(RosegoldDragon::Brain::ParseError, /must be a number/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "move_to", "args": {"x": "10", "y": 64, "z": 5}, "reason": "Bad type"}))
      end
    end

    it "rejects gather_blocks when name is missing or empty" do
      expect_raises(RosegoldDragon::Brain::ParseError, /missing required string arg 'name'/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "gather_blocks", "args": {"count": 4}, "reason": "Missing name"}))
      end

      expect_raises(RosegoldDragon::Brain::ParseError, /non-empty string/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "gather_blocks", "args": {"name": "   ", "count": 4}, "reason": "Blank name"}))
      end
    end

    it "rejects gather_blocks with invalid count type or out-of-range count" do
      expect_raises(RosegoldDragon::Brain::ParseError, /must be an integer/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "gather_blocks", "args": {"name": "oak_log", "count": "4"}, "reason": "String count"}))
      end

      expect_raises(RosegoldDragon::Brain::ParseError, /must be in 1..64/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "gather_blocks", "args": {"name": "oak_log", "count": 0}, "reason": "Zero"}))
      end

      expect_raises(RosegoldDragon::Brain::ParseError, /must be in 1..64/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "gather_blocks", "args": {"name": "oak_log", "count": 999}, "reason": "Too many"}))
      end
    end

    it "rejects invalid wait_or_unstuck ticks out of range" do
      expect_raises(RosegoldDragon::Brain::ParseError, /must be in 1..200/) do
        RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "wait_or_unstuck", "args": {"ticks": 500}, "reason": "Too long"}))
      end
    end
  end
end
