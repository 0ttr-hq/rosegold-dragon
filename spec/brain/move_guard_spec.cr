require "../spec_helper"

private def guard_snapshot(
  *,
  pos_y : Float64 = 65.0,
  mem : RosegoldDragon::Brain::Memory = RosegoldDragon::Brain::Memory.new,
  blocks : Array(RosegoldDragon::Brain::NearbyBlock) = [] of RosegoldDragon::Brain::NearbyBlock,
  threats : Array(RosegoldDragon::Brain::NearbyEntity) = [] of RosegoldDragon::Brain::NearbyEntity,
) : RosegoldDragon::Brain::StateSnapshot
  RosegoldDragon::Brain::StateSnapshot.new(
    tick: 100_i64,
    goal: "Test goal",
    dimension: "minecraft:overworld",
    time_of_day: 2000_i64,
    pos: RosegoldDragon::Brain::Vec3Data.new(0.0, pos_y, 0.0),
    health: 20.0,
    food: 20,
    saturation: 5.0,
    stuck: false,
    last_action: nil,
    inventory: {} of String => Int32,
    nearby_blocks: blocks,
    nearby_entities: [] of RosegoldDragon::Brain::NearbyEntity,
    recent_outcomes: [] of RosegoldDragon::Brain::ActionOutcome,
    phase: "m2.s0_base_kit",
    memory: mem,
    threats: threats,
  )
end

describe RosegoldDragon::Brain::MoveGuard do
  it "accepts targets within 4 blocks of waypoint, block, threat, or other entity" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("home_portal", "overworld", 20, 66, -10)
    block = RosegoldDragon::Brain::NearbyBlock.new("oak_log", -12, 65, 8, 14.4)
    threat = RosegoldDragon::Brain::NearbyEntity.new(1_i64, "zombie", 15.0, 65.0, 15.0, 21.2)
    other = RosegoldDragon::Brain::NearbyEntity.new(2_i64, "cow", -8.0, 64.0, -8.0, 11.3)
    snap = guard_snapshot(mem: mem, blocks: [block], threats: [threat])

    RosegoldDragon::Brain::MoveGuard.validate(22.0, 66.0, -10.0, snap, "explore {\"distance\": 32}").allowed.should be_true
    RosegoldDragon::Brain::MoveGuard.validate(-12.0, 65.0, 10.0, snap, "explore {\"distance\": 32}").allowed.should be_true
    RosegoldDragon::Brain::MoveGuard.validate(16.0, 65.0, 15.0, snap, "explore {\"distance\": 32}").allowed.should be_true
    RosegoldDragon::Brain::MoveGuard.validate(-8.0, 65.0, -8.0, snap, "explore {\"distance\": 32}", [other]).allowed.should be_true
  end

  it "rejects invented coordinates far from anchors but allows lava_pool waypoint even beyond 24 vertical blocks" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("lava_pool", "overworld", -38, 35, -41)
    snap = guard_snapshot(pos_y: 65.0, mem: mem)

    invented = RosegoldDragon::Brain::MoveGuard.validate(50.0, 65.0, 50.0, snap, "explore {\"distance\": 32}")
    invented.allowed.should be_false

    # lava_pool at y=35 is 30 blocks below bot at y=65, but it is a known
    # memory waypoint so the move should be allowed.
    lava = RosegoldDragon::Brain::MoveGuard.validate(-38.0, 35.0, -41.0, snap, "explore {\"distance\": 32}")
    lava.allowed.should be_true
  end

  it "allows vertical distance over 24 when recommended step explicitly names that target" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("death", "overworld", -38, 35, -41)
    snap = guard_snapshot(pos_y: 65.0, mem: mem)

    res = RosegoldDragon::Brain::MoveGuard.validate(-38.0, 35.0, -41.0, snap, "move_to {\"x\": -38, \"y\": 35, \"z\": -41}")
    res.allowed.should be_true
  end

  it "builds a failed ToolExecution telling the bot to follow the recommended step" do
    exec = RosegoldDragon::Brain::MoveGuard.reject_execution(-38.0, 35.0, -41.0, "vertical distance exceeds 24", "explore {\"distance\": 32, \"direction\": \"east\"}")
    exec.ok.should be_false
    exec.summary.should contain("Follow the recommended step")
    exec.summary.should contain("explore")
    exec.details["rejected"].as_bool.should be_true
  end
end
