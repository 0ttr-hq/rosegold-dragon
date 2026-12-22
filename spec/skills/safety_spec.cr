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
end
