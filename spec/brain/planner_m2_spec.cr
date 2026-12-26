require "../spec_helper"

describe "M2 Planner prompt, tool validation, and single recent_outcomes" do
  it "keeps M0 and M1 system prompt identical and rejects M2 tools" do
    m0_prompt = RosegoldDragon::Brain::Planner.system_prompt("M0")
    m1_prompt = RosegoldDragon::Brain::Planner.system_prompt("M1")
    m0_prompt.should eq(RosegoldDragon::Brain::Planner::SYSTEM_PROMPT)
    m1_prompt.should eq(RosegoldDragon::Brain::Planner::SYSTEM_PROMPT)

    expect_raises(RosegoldDragon::Brain::ParseError, /Unknown tool/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "build_portal", "args": {"method": "auto"}}), milestone: "M1")
    end
  end

  it "builds an M2 system prompt within 700 estimated tokens listing all 17 tools" do
    m2_prompt = RosegoldDragon::Brain::Planner.system_prompt("M2")
    est_tokens = (m2_prompt.bytesize + 3) // 4
    est_tokens.should be <= 700

    RosegoldDragon::Brain::Planner.allowed_tools("M2").size.should eq(17)
    RosegoldDragon::Brain::Planner.allowed_tools("M2").each do |tool_name|
      m2_prompt.should contain(tool_name)
    end
    m2_prompt.should contain("Recommended next step")
    m2_prompt.should contain("survival, night, health, food, and threats")
    m2_prompt.should_not contain("health <= 8")
  end

  it "validates all 7 new M2 tools and defaults" do
    c1 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "mine_ore", "args": {"ore": "iron", "count": 7}}), milestone: "M2")
    c1.args["ore"].as_s.should eq("iron")
    c1.args["count"].as_i.should eq(7)

    c1b = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "mine_ore", "args": {"ore": "lava_search", "count": 1}}), milestone: "M2")
    c1b.args["ore"].as_s.should eq("lava_search")
    c1b.args["count"].as_i.should eq(1)

    c2 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "collect_fluid", "args": {"fluid": "lava"}}), milestone: "M2")
    c2.args["fluid"].as_s.should eq("lava")

    c3 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "build_portal"}), milestone: "M2")
    c3.args["method"].as_s.should eq("auto")

    c4 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "enter_portal", "args": {}}), milestone: "M2")
    c4.tool.should eq("enter_portal")

    c5 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "nether_travel", "args": {"direction": "north"}}), milestone: "M2")
    c5.args["distance"].as_i.should eq(64)
    c5.args["mode"].as_s.should eq("tunnel")

    c6 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "fight_blazes", "args": {"count": 6, "max_time_s": 120}}), milestone: "M2")
    c6.args["count"].as_i.should eq(6)
    c6.args["max_time_s"].as_i.should eq(120)

    c7 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "retreat", "args": {"to": "cover"}}), milestone: "M2")
    c7.args["to"].as_s.should eq("cover")
  end

  it "rejects out-of-range and unknown arguments for M2 tools" do
    expect_raises(RosegoldDragon::Brain::ParseError, /1\.\.32/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "mine_ore", "args": {"ore": "iron", "count": 40}}), milestone: "M2")
    end

    expect_raises(RosegoldDragon::Brain::ParseError, /Unknown arg/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "mine_ore", "args": {"ore": "iron", "count": 4, "depth": 16}}), milestone: "M2")
    end

    expect_raises(RosegoldDragon::Brain::ParseError, /fluid/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "collect_fluid", "args": {"fluid": "milk"}}), milestone: "M2")
    end

    expect_raises(RosegoldDragon::Brain::ParseError, /method/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "build_portal", "args": {"method": "magic"}}), milestone: "M2")
    end

    expect_raises(RosegoldDragon::Brain::ParseError, /Unknown arg/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "enter_portal", "args": {"force": true}}), milestone: "M2")
    end

    expect_raises(RosegoldDragon::Brain::ParseError, /16\.\.128/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "nether_travel", "args": {"direction": "east", "distance": 8}}), milestone: "M2")
    end

    expect_raises(RosegoldDragon::Brain::ParseError, /30\.\.300/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "fight_blazes", "args": {"count": 4, "max_time_s": 500}}), milestone: "M2")
    end

    expect_raises(RosegoldDragon::Brain::ParseError, /to/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "retreat", "args": {"to": "spawn"}}), milestone: "M2")
    end
  end

  it "includes recent_outcomes only once in the user message payload" do
    snap = RosegoldDragon::Brain::StateSnapshot.new(
      tick: 100_i64,
      goal: "Test goal",
      dimension: "minecraft:overworld",
      time_of_day: 1000_i64,
      pos: RosegoldDragon::Brain::Vec3Data.new(0.0, 64.0, 0.0),
      health: 20.0,
      food: 20,
      saturation: 5.0,
      stuck: false,
      last_action: nil,
      inventory: {"iron_ingot" => 4},
      nearby_blocks: [] of RosegoldDragon::Brain::NearbyBlock,
      nearby_entities: [] of RosegoldDragon::Brain::NearbyEntity,
      recent_outcomes: [RosegoldDragon::Brain::ActionOutcome.new(1, "mine_ore", true, "ok")],
    )

    msg = RosegoldDragon::Brain::Planner.build_user_message(snap)
    msg.scan("recent_outcomes").size.should eq(1)
  end
end
