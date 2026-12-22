require "../spec_helper"

describe "M1 Planner tools & Snapshot extensions" do
  it "parses craft_item with default and explicit count" do
    c1 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "craft_item", "args": {"item": "stone_pickaxe"}, "reason": "Upgrade tool"}))
    c1.tool.should eq("craft_item")
    c1.args["item"].as_s.should eq("stone_pickaxe")
    c1.args["count"].as_i.should eq(1)

    c2 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "craft_item", "args": {"item": "planks", "count": 8}, "reason": "Planks"}))
    c2.args["count"].as_i.should eq(8)

    expect_raises(RosegoldDragon::Brain::ParseError, /missing required string arg 'item'/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "craft_item", "args": {"count": 1}}))
    end
  end

  it "parses smelt_item with default fuel and count" do
    s1 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "smelt_item", "args": {"input": "beef", "count": 4}, "reason": "Cook food"}))
    s1.tool.should eq("smelt_item")
    s1.args["input"].as_s.should eq("beef")
    s1.args["count"].as_i.should eq(4)
    s1.args["fuel"].as_s.should eq("auto")

    s2 = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "smelt_item", "args": {"input": "raw_iron", "fuel": "coal"}}))
    s2.args["count"].as_i.should eq(1)
    s2.args["fuel"].as_s.should eq("coal")
  end

  it "parses hunt_mobs, eat_food, build_shelter, and explore" do
    h = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "hunt_mobs", "reason": "Need food"}))
    h.args["mob_type"].as_s.should eq("food")
    h.args["count"].as_i.should eq(2)
    h.args["max_time_s"].as_i.should eq(30)

    e = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "eat_food", "reason": "Low hunger"}))
    e.tool.should eq("eat_food")

    b = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "build_shelter", "args": {}, "reason": "Nightfall"}))
    b.tool.should eq("build_shelter")

    ex = RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "explore", "args": {"distance": 32, "direction": "north"}, "reason": "Find cows"}))
    ex.args["distance"].as_i.should eq(32)
    ex.args["direction"].as_s.should eq("north")

    expect_raises(RosegoldDragon::Brain::ParseError, /direction/) do
      RosegoldDragon::Brain::Planner.parse_tool_call(%({"tool": "explore", "args": {"direction": "upwards"}}))
    end
  end

  it "serializes and preserves in_shelter on StateSnapshot" do
    snap = RosegoldDragon::Brain::StateSnapshot.new(
      tick: 500_i64,
      goal: "Survive night 1",
      dimension: "minecraft:overworld",
      time_of_day: 13000_i64,
      pos: RosegoldDragon::Brain::Vec3Data.new(0.5, 64.0, 0.5),
      health: 20.0,
      food: 20,
      saturation: 5.0,
      stuck: false,
      last_action: "build_shelter: ok",
      inventory: {"stone_pickaxe" => 1, "stone_sword" => 1},
      nearby_blocks: [] of RosegoldDragon::Brain::NearbyBlock,
      nearby_entities: [] of RosegoldDragon::Brain::NearbyEntity,
      recent_outcomes: [] of RosegoldDragon::Brain::ActionOutcome,
      in_shelter: true,
    )

    snap.in_shelter.should be_true
    JSON.parse(snap.to_json)["in_shelter"].as_bool.should be_true
    snap.bounded(2000).in_shelter.should be_true
  end
end
