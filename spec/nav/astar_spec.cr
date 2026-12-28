require "../spec_helper"

describe RosegoldDragon::Nav::BlockPos do
  it "supports plus, manhattan, euclid, equality, and hashing" do
    a = RosegoldDragon::Nav::BlockPos.new(1, 64, -2)
    b = a.plus(3, 0, 4)

    b.should eq(RosegoldDragon::Nav::BlockPos.new(4, 64, 2))
    a.manhattan(b).should eq(7)
    a.euclid(b).should be_close(5.0, 1e-6)

    set = Set{a}
    set.includes?(RosegoldDragon::Nav::BlockPos.new(1, 64, -2)).should be_true
    set.includes?(b).should be_false
  end
end

describe RosegoldDragon::Nav::AStar do
  it "finds a flat path using Walk steps" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    start = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(6, 64, 4)

    path = RosegoldDragon::Nav::AStar.find_path(world, start, goal, RosegoldDragon::Nav::PathOptions.new(goal_tolerance: 0))
    path.should_not be_nil
    steps = path.not_nil!
    steps.last.pos.should eq(goal)
    steps.all? { |s| s.move == RosegoldDragon::Nav::MoveKind::Walk }.should be_true
  end

  it "steps up +1 Y onto ledges and respects headroom" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    # Build a 1-block elevated platform at x >= 3
    world.fill(3, 64, -2, 8, 64, 2, "stone")

    start = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(5, 65, 0)

    path = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 0),
    )
    path.should_not be_nil
    steps = path.not_nil!
    steps.last.pos.should eq(goal)
    steps.any? { |s| s.move == RosegoldDragon::Nav::MoveKind::StepUp }.should be_true
  end

  it "allows safe drops up to 3 blocks and rejects lethal >3 block drops onto stone" do
    # Safe 3-block drop
    world_safe = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60)
    world_safe.fill(-2, 61, -2, 2, 63, 2, "stone") # ledge at y=63, feet at 64 -> drop to 61 (3 blocks)
    start = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(4, 61, 0)

    path = RosegoldDragon::Nav::AStar.find_path(
      world_safe,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 0),
    )
    path.should_not be_nil
    path.not_nil!.any? { |s| s.move == RosegoldDragon::Nav::MoveKind::Drop }.should be_true

    # Lethal 5-block drop onto stone (no way down without digging/bridging)
    world_lethal = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 58)
    world_lethal.fill(-2, 59, -2, 2, 63, 2, "stone") # feet at 64 -> ground at 58, landing 59 (drop=5)
    goal_low = RosegoldDragon::Nav::BlockPos.new(4, 59, 0)

    lethal_path = RosegoldDragon::Nav::AStar.find_path(
      world_lethal,
      start,
      goal_low,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 0),
    )
    lethal_path.should be_nil

    # Same 5-block drop into water IS safe
    world_lethal.fill(3, 59, -1, 5, 59, 1, "water")
    water_goal = RosegoldDragon::Nav::BlockPos.new(4, 59, 0)
    water_path = RosegoldDragon::Nav::AStar.find_path(
      world_lethal,
      start,
      water_goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 0),
    )
    water_path.should_not be_nil
    water_path.not_nil!.any? { |s| s.move == RosegoldDragon::Nav::MoveKind::Drop }.should be_true
  end

  it "routes strictly around lava, fire, cactus, and magma blocks" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    # Put a strip of hazards across x=3, z=-2..2 leaving z=4 open
    world.fill(3, 64, -2, 3, 64, 0, "lava")
    world.set(3, 64, 1, "fire")
    world.set(3, 64, 2, "cactus")
    world.set(3, 63, 3, "magma_block")

    start = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(6, 64, 0)

    path = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 0),
    )
    path.should_not be_nil
    path.not_nil!.each do |step|
      RosegoldDragon::Nav::Hazards.hazard?(world.block_name(step.pos)).should be_false
      RosegoldDragon::Nav::Hazards.hazard?(world.block_name(step.pos.plus(0, -1, 0))).should be_false
    end
  end

  it "digs through walls when allow_dig is true and refuses when allow_dig is false" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    # Full wall along x=3 from z=-10..10, height 64..68
    world.fill(3, 64, -10, 3, 68, 10, "dirt")

    start = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(6, 64, 0)

    blocked = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, max_radius: 8, goal_tolerance: 0),
    )
    blocked.should be_nil

    dug = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: false, max_radius: 8, goal_tolerance: 0),
    )
    dug.should_not be_nil
    dig_steps = dug.not_nil!.select { |s| s.move == RosegoldDragon::Nav::MoveKind::DigThrough }
    dig_steps.should_not be_empty
    dig_steps.first.dig_positions.size.should eq(2)
  end

  it "bridges across a deep chasm when allow_bridge is true" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    # Carve a 3-wide, 10-deep chasm across x=3..5
    world.fill(3, 54, -10, 5, 63, 10, "air")

    start = RosegoldDragon::Nav::BlockPos.new(1, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(7, 64, 0)

    no_bridge = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, max_radius: 8, goal_tolerance: 0),
    )
    no_bridge.should be_nil

    bridged = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: true, allow_pillar: false, max_radius: 8, goal_tolerance: 0),
    )
    bridged.should_not be_nil
    bridge_steps = bridged.not_nil!.select { |s| s.move == RosegoldDragon::Nav::MoveKind::Bridge }
    bridge_steps.size.should eq(3)
    bridge_steps.all? { |s| !s.place_pos.nil? }.should be_true
  end

  it "pillars up onto a 2-block high cliff when allow_pillar is true" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    # 2-block high plateau at x >= 2 (surface at y=65, standing at y=66)
    world.fill(2, 64, -8, 8, 65, 8, "stone")

    start = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(3, 66, 0)

    no_pillar = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, max_radius: 6, goal_tolerance: 0),
    )
    no_pillar.should be_nil

    pillared = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: true, max_radius: 6, goal_tolerance: 0),
    )
    pillared.should_not be_nil
    pillared.not_nil!.any? { |s| s.move == RosegoldDragon::Nav::MoveKind::Pillar }.should be_true
    pillared.not_nil!.last.pos.should eq(goal)
  end

  it "swims across a water channel and climbs out onto the bank" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    world.fill(2, 62, -6, 4, 63, 6, "water")

    start = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(6, 64, 0)

    path = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, max_radius: 8, goal_tolerance: 0),
    )
    path.should_not be_nil
    path.not_nil!.any? { |s| s.move == RosegoldDragon::Nav::MoveKind::Swim }.should be_true
    path.not_nil!.last.pos.should eq(goal)
  end

  it "routes around deep water with overworld profile when a dry detour is cheaper" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    # 2-block deep water channel across x=3..4, z=-2..2 with dry detour at z=3.
    world.fill(3, 62, -2, 4, 63, 2, "water")

    start = RosegoldDragon::Nav::BlockPos.new(1, 64, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(6, 64, 0)
    opts = RosegoldDragon::Nav::PathOptions.new(
      allow_dig: false,
      allow_bridge: false,
      allow_pillar: false,
      max_radius: 10,
      goal_tolerance: 0,
      hazard_profile: RosegoldDragon::Nav::Hazards.profile("overworld"),
    )

    path = RosegoldDragon::Nav::AStar.find_path(world, start, goal, opts)
    path.should_not be_nil
    path.not_nil!.any? { |s| world.water?(s.pos) }.should be_false
  end

  it "never ends a path with the head under water" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60)
    world.fill(1, 61, -2, 5, 63, 2, "water")
    start = RosegoldDragon::Nav::BlockPos.new(0, 61, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(3, 61, 0)

    path = RosegoldDragon::Nav::AStar.find_path(
      world,
      start,
      goal,
      RosegoldDragon::Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 0),
    )
    path.should be_nil
  end

  it "enforces max_water_depth in A* while allowing 1-block shallow water" do
    world_shallow = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 62)
    world_shallow.fill(2, 63, -4, 3, 63, 4, "water")
    world_shallow.set(0, 63, 0, "stone")
    world_shallow.set(1, 63, 0, "stone")
    world_shallow.set(4, 63, 0, "stone")
    world_shallow.set(5, 63, 0, "stone")
    opts = RosegoldDragon::Nav::PathOptions.new(
      allow_dig: false,
      allow_bridge: false,
      allow_pillar: false,
      max_radius: 8,
      goal_tolerance: 0,
      max_water_depth: 1,
    )
    shallow_path = RosegoldDragon::Nav::AStar.find_path(
      world_shallow,
      RosegoldDragon::Nav::BlockPos.new(0, 64, 0),
      RosegoldDragon::Nav::BlockPos.new(5, 64, 0),
      opts,
    )
    shallow_path.should_not be_nil

    world_deep = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 61)
    world_deep.fill(2, 62, -10, 3, 63, 10, "water")
    world_deep.fill(-2, 62, -10, 1, 63, 10, "stone")
    world_deep.fill(4, 62, -10, 8, 63, 10, "stone")
    deep_path = RosegoldDragon::Nav::AStar.find_path(
      world_deep,
      RosegoldDragon::Nav::BlockPos.new(0, 64, 0),
      RosegoldDragon::Nav::BlockPos.new(5, 64, 0),
      opts,
    )
    deep_path.should be_nil
  end

  it "digs an upward staircase out of a sealed underground shelter" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    # Sealed 1x2 pocket at (0, 56, 0) surrounded by stone on all sides and overhead.
    world.set(0, 56, 0, "air")
    world.set(0, 57, 0, "air")

    start = RosegoldDragon::Nav::BlockPos.new(0, 56, 0)
    goal = RosegoldDragon::Nav::BlockPos.new(8, 64, 0)
    opts = RosegoldDragon::Nav::PathOptions.new(
      allow_dig: true,
      allow_bridge: true,
      allow_pillar: true,
      max_nodes: 4000,
      max_radius: 16,
      goal_tolerance: 1,
    )

    path = RosegoldDragon::Nav::AStar.find_path(world, start, goal, opts)
    path.should_not be_nil
    steps = path.not_nil!
    steps.any? { |s| s.move == RosegoldDragon::Nav::MoveKind::DigThrough }.should be_true
    steps.last.pos.y.should eq(64)
  end

  it "caps step_max_duration to remaining deadline or returns zero when expired" do
    RosegoldDragon::Nav::Executor.step_max_duration(nil, 8.seconds).should eq(8.seconds)
    RosegoldDragon::Nav::Executor.step_max_duration(Time.instant + 30.seconds, 8.seconds).should eq(8.seconds)

    short = RosegoldDragon::Nav::Executor.step_max_duration(Time.instant + 2.seconds, 8.seconds)
    short.should be > 1.second
    short.should be <= 2.seconds

    RosegoldDragon::Nav::Executor.step_max_duration(Time.instant - 1.second, 8.seconds).should eq(Time::Span.zero)
  end
end
