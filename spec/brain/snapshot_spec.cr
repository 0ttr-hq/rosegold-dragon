require "../spec_helper"

private def sample_snapshot(
  blocks_count : Int32 = 6,
  entities_count : Int32 = 4,
  inventory_count : Int32 = 4,
  outcomes_count : Int32 = 2,
) : RosegoldDragon::Brain::StateSnapshot
  inv = {} of String => Int32
  inventory_count.times do |i|
    inv["item_type_#{i}"] = i + 1
  end

  blocks = Array.new(blocks_count) do |i|
    RosegoldDragon::Brain::NearbyBlock.new(
      name: i.even? ? "oak_log" : "water",
      x: 10 + i,
      y: 64,
      z: -20 - i,
      dist: (i + 1).to_f64,
    )
  end

  entities = Array.new(entities_count) do |i|
    RosegoldDragon::Brain::NearbyEntity.new(
      id: (1000 + i).to_i64,
      type: i.even? ? "sheep" : "item",
      x: 12.5 + i,
      y: 64.0,
      z: -15.5 - i,
      dist: (i + 2).to_f64,
    )
  end

  outcomes = Array.new(outcomes_count) do |i|
    RosegoldDragon::Brain::ActionOutcome.new(
      turn: i + 1,
      tool: "move_to",
      ok: true,
      summary: "Moved to target step #{i + 1}",
    )
  end

  RosegoldDragon::Brain::StateSnapshot.new(
    tick: 120_i64,
    goal: "Gather 4 oak_log blocks",
    dimension: "minecraft:overworld",
    time_of_day: 2400_i64,
    pos: RosegoldDragon::Brain::Vec3Data.new(10.25, 64.0, -18.75),
    health: 20.0,
    food: 20,
    saturation: 5.0,
    stuck: false,
    last_action: "move_to: Moved 4.5m",
    inventory: inv,
    nearby_blocks: blocks,
    nearby_entities: entities,
    recent_outcomes: outcomes,
  )
end

describe RosegoldDragon::Brain::StateSnapshot do
  it "serializes core fields to JSON cleanly" do
    snapshot = sample_snapshot
    parsed = JSON.parse(snapshot.to_json)

    parsed["tick"].as_i64.should eq(120_i64)
    parsed["goal"].as_s.should eq("Gather 4 oak_log blocks")
    parsed["dimension"].as_s.should eq("minecraft:overworld")
    parsed["health"].as_f.should eq(20.0)
    parsed["food"].as_i.should eq(20)
    parsed["pos"]["x"].as_f.should eq(10.25)
    parsed["nearby_blocks"].as_a.size.should eq(6)
    parsed["nearby_entities"].as_a.size.should eq(4)
  end

  it "stays well under 2000 estimated tokens for normal snapshots" do
    snapshot = sample_snapshot
    snapshot.estimated_tokens.should be <= 2000
    snapshot.bounded(2000).to_json.should eq(snapshot.to_json)
  end

  it "trims oversized blocks, entities, outcomes, and inventory to stay within budget" do
    oversized = sample_snapshot(
      blocks_count: 150,
      entities_count: 150,
      inventory_count: 120,
      outcomes_count: 40,
    )
    oversized.estimated_tokens.should be > 2000

    bounded = oversized.bounded(2000)
    bounded.estimated_tokens.should be <= 2000

    # Preserves core player vitals, coordinates, and goal
    bounded.tick.should eq(oversized.tick)
    bounded.goal.should eq(oversized.goal)
    bounded.dimension.should eq(oversized.dimension)
    bounded.pos.should eq(oversized.pos)
    bounded.health.should eq(oversized.health)
    bounded.food.should eq(oversized.food)
    bounded.saturation.should eq(oversized.saturation)
    bounded.stuck.should eq(oversized.stuck)

    # Entities and blocks trimmed deterministically
    bounded.nearby_entities.size.should be < oversized.nearby_entities.size
    bounded.nearby_blocks.size.should be <= oversized.nearby_blocks.size
  end

  it "trims inventory when blocks, entities, and outcomes alone are insufficient" do
    inv_heavy = sample_snapshot(
      blocks_count: 0,
      entities_count: 0,
      inventory_count: 500,
      outcomes_count: 0,
    )
    inv_heavy.estimated_tokens.should be > 2000

    bounded = inv_heavy.bounded(2000)
    bounded.estimated_tokens.should be <= 2000
    bounded.inventory.size.should be < inv_heavy.inventory.size
    bounded.health.should eq(20.0)
    bounded.goal.should eq("Gather 4 oak_log blocks")
  end
end
