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
end
