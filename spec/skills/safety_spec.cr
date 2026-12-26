require "../spec_helper"

describe RosegoldDragon::Skills::Safety do
  describe ".evaluate" do
    it "prioritizes EscapeFireLava above all other hazards" do
      kind = RosegoldDragon::Skills::Safety.evaluate(
        health: 6.0,
        food: 4,
        head_in_water: true,
        in_fire_or_lava: true,
        nearest_hostile_dist: 2.0,
        has_food: true,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::EscapeFireLava)
    end

    it "returns SwimUp when head is submerged in water" do
      kind = RosegoldDragon::Skills::Safety.evaluate(
        health: 18.0,
        food: 18,
        head_in_water: true,
        in_fire_or_lava: false,
        nearest_hostile_dist: nil,
        has_food: true,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::SwimUp)
    end

    it "returns RetreatHostile when a hostile mob is within 5 blocks at low HP" do
      kind = RosegoldDragon::Skills::Safety.evaluate(
        health: 10.0,
        food: 14,
        head_in_water: false,
        in_fire_or_lava: false,
        nearest_hostile_dist: 4.5,
        has_food: true,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::RetreatHostile)
    end

    it "returns RetreatHostile when a creeper is nearby even at full HP" do
      kind = RosegoldDragon::Skills::Safety.evaluate(
        health: 20.0,
        food: 20,
        head_in_water: false,
        in_fire_or_lava: false,
        nearest_hostile_dist: 3.0,
        has_food: true,
        creeper_nearby: true,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::RetreatHostile)
    end

    it "returns EatLowHP when health <= 10.0 and food is available" do
      kind = RosegoldDragon::Skills::Safety.evaluate(
        health: 8.0,
        food: 14,
        head_in_water: false,
        in_fire_or_lava: false,
        nearest_hostile_dist: 12.0,
        has_food: true,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::EatLowHP)
    end

    it "returns None when health <= 10.0 but no food is available and no hostile is close" do
      kind = RosegoldDragon::Skills::Safety.evaluate(
        health: 8.0,
        food: 14,
        head_in_water: false,
        in_fire_or_lava: false,
        nearest_hostile_dist: 12.0,
        has_food: false,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::None)
    end

    it "returns None when healthy and safe" do
      kind = RosegoldDragon::Skills::Safety.evaluate(
        health: 20.0,
        food: 20,
        head_in_water: false,
        in_fire_or_lava: false,
        nearest_hostile_dist: 10.0,
        has_food: true,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::None)
    end
  end

  describe ".evaluate_nether" do
    it "stays inactive outside the Nether" do
      kind = RosegoldDragon::Skills::Safety.evaluate_nether(
        dimension: "minecraft:overworld",
        health: 20.0,
        food: 20,
        in_fire_or_lava: false,
        has_food: true,
        fireball_closing: true,
        ghast_in_open: true,
      )
      kind.should eq(RosegoldDragon::Skills::Safety::InterruptKind::None)
    end

    it "triggers SidestepFireball, GhastCover, PillarThreat, and TunnelWitherSkeleton in priority order" do
      RosegoldDragon::Skills::Safety.evaluate_nether(
        "minecraft:the_nether", 20.0, 20, false, true,
        fireball_closing: true, ghast_in_open: true,
      ).should eq(RosegoldDragon::Skills::Safety::InterruptKind::SidestepFireball)

      RosegoldDragon::Skills::Safety.evaluate_nether(
        "minecraft:the_nether", 20.0, 20, false, true,
        ghast_in_open: true, hoglin_or_brute_dist: 4.0,
      ).should eq(RosegoldDragon::Skills::Safety::InterruptKind::GhastCover)

      RosegoldDragon::Skills::Safety.evaluate_nether(
        "minecraft:the_nether", 20.0, 20, false, true,
        hoglin_or_brute_dist: 6.0,
      ).should eq(RosegoldDragon::Skills::Safety::InterruptKind::PillarThreat)

      RosegoldDragon::Skills::Safety.evaluate_nether(
        "minecraft:the_nether", 20.0, 20, false, true,
        wither_skeleton_dist: 5.0,
      ).should eq(RosegoldDragon::Skills::Safety::InterruptKind::TunnelWitherSkeleton)
    end

    it "computes closing projectile and perpendicular sidestep vectors" do
      RosegoldDragon::Skills::Safety.closing_projectile?(0.0, 64.0, 0.0, 10.0, 64.0, 0.0, -0.5, 0.0, 0.0).should be_true
      RosegoldDragon::Skills::Safety.closing_projectile?(0.0, 64.0, 0.0, 10.0, 64.0, 0.0, 0.5, 0.0, 0.0).should be_false

      sx, sz = RosegoldDragon::Skills::Safety.sidestep_vector(0.0, 0.0, 10.0, 0.0, 3.0)
      sx.should be_close(0.0, 1e-6)
      sz.should be_close(3.0, 1e-6)
    end
  end

  describe ".plan_swim_escape" do
    it "returns AlreadyDry when head block is breathable air" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      feet = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
      plan = RosegoldDragon::Skills::Safety.plan_swim_escape(world, feet)
      plan.kind.should eq(RosegoldDragon::Skills::Safety::SwimEscapeKind::AlreadyDry)
    end

    it "returns SwimUpOpen when water column opens directly to air" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 58)
      world.fill(-2, 59, -2, 2, 62, 2, "water")
      feet = RosegoldDragon::Nav::BlockPos.new(0, 59, 0)
      plan = RosegoldDragon::Skills::Safety.plan_swim_escape(world, feet)
      plan.kind.should eq(RosegoldDragon::Skills::Safety::SwimEscapeKind::SwimUpOpen)
      plan.air_y.should eq(63)
    end

    it "chooses MoveToAirColumn around an overhang while ignoring walled-off columns" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 58)
      world.fill(-4, 59, -4, 4, 62, 4, "water")
      # Solid overhang directly above (0, 59, 0), open air column at (2, 63, 0).
      world.fill(-1, 63, -2, 1, 63, 2, "stone")
      # Wall off x=-1 so the bot cannot swim west.
      world.fill(-1, 59, -2, -1, 62, 2, "stone")

      feet = RosegoldDragon::Nav::BlockPos.new(0, 59, 0)
      plan = RosegoldDragon::Skills::Safety.plan_swim_escape(world, feet)
      plan.kind.should eq(RosegoldDragon::Skills::Safety::SwimEscapeKind::MoveToAirColumn)
      target = plan.target.not_nil!
      target.x.should eq(2)
      plan.air_y.should eq(63)
    end

    it "chooses DigCeiling through a 1-block or 2-block breakable roof without lava" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      world.fill(-1, 60, -1, 1, 61, 1, "stone")
      world.set(0, 60, 0, "water")
      world.set(0, 61, 0, "water")
      world.set(0, 62, 0, "stone")
      world.set(0, 63, 0, "dirt")
      feet = RosegoldDragon::Nav::BlockPos.new(0, 60, 0)

      plan2 = RosegoldDragon::Skills::Safety.plan_swim_escape(world, feet)
      plan2.kind.should eq(RosegoldDragon::Skills::Safety::SwimEscapeKind::DigCeiling)
      plan2.dig_targets.should eq([
        RosegoldDragon::Nav::BlockPos.new(0, 62, 0),
        RosegoldDragon::Nav::BlockPos.new(0, 63, 0),
      ])
      plan2.air_y.should eq(64)

      world.set(0, 63, 0, "air")
      plan1 = RosegoldDragon::Skills::Safety.plan_swim_escape(world, feet)
      plan1.kind.should eq(RosegoldDragon::Skills::Safety::SwimEscapeKind::DigCeiling)
      plan1.dig_targets.should eq([RosegoldDragon::Nav::BlockPos.new(0, 62, 0)])
      plan1.air_y.should eq(63)
    end

    it "chooses DigAirPocket sideways when trapped under thick ceiling or urgent_pocket is true" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      # Flooded 1x2 shaft buried in stone with solid ceiling above.
      world.set(0, 50, 0, "water")
      world.set(0, 51, 0, "water")
      feet = RosegoldDragon::Nav::BlockPos.new(0, 50, 0)

      plan = RosegoldDragon::Skills::Safety.plan_swim_escape(world, feet)
      plan.kind.should eq(RosegoldDragon::Skills::Safety::SwimEscapeKind::DigAirPocket)
      plan.target.should_not be_nil
      plan.seal_pos.should_not be_nil
      plan.dig_targets.size.should eq(4)

      # Urgent pocket prefers sideways pocket over a deep open climb.
      deep = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      deep.fill(0, 50, 0, 0, 59, 0, "water")
      deep.fill(0, 60, 0, 0, 64, 0, "air")
      urgent = RosegoldDragon::Skills::Safety.plan_swim_escape(deep, feet, urgent_pocket: true)
      urgent.kind.should eq(RosegoldDragon::Skills::Safety::SwimEscapeKind::DigAirPocket)
      urgent.seal_pos.should_not be_nil
    end
  end
end
