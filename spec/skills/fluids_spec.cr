require "../spec_helper"

describe RosegoldDragon::Skills::Fluids do
  describe ".approach_waypoint" do
    it "returns target directly when within max_leg and max_drop" do
      from = RosegoldDragon::Nav::BlockPos.new(10, 64, 10)
      to = RosegoldDragon::Nav::BlockPos.new(16, 60, 14)
      RosegoldDragon::Skills::Fluids.approach_waypoint(from, to, max_leg: 16, max_drop: 8).should eq(to)
    end

    it "returns target when from equals to" do
      pos = RosegoldDragon::Nav::BlockPos.new(5, 64, -3)
      RosegoldDragon::Skills::Fluids.approach_waypoint(pos, pos, max_leg: 16, max_drop: 8).should eq(pos)
    end

    it "clamps leg length and downward drop on an underground lava approach" do
      from = RosegoldDragon::Nav::BlockPos.new(98, 80, -21)
      to = RosegoldDragon::Nav::BlockPos.new(106, 49, -57)
      wp = RosegoldDragon::Skills::Fluids.approach_waypoint(from, to, max_leg: 16, max_drop: 8)

      from.euclid(wp).should be <= 16.5
      (from.y - wp.y).should be <= 8
      (from.y - wp.y).should be > 0
      wp.euclid(to).should be < from.euclid(to)
      wp.x.should be > from.x
      wp.z.should be < from.z
    end

    it "clamps vertical drop to max_drop even when horizontal distance is zero" do
      from = RosegoldDragon::Nav::BlockPos.new(0, 70, 0)
      to = RosegoldDragon::Nav::BlockPos.new(0, 40, 0)
      wp = RosegoldDragon::Skills::Fluids.approach_waypoint(from, to, max_leg: 16, max_drop: 8)
      wp.should eq(RosegoldDragon::Nav::BlockPos.new(0, 62, 0))
    end

    it "steps horizontally along the straight line up to max_leg" do
      from = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
      to = RosegoldDragon::Nav::BlockPos.new(40, 64, 0)
      wp = RosegoldDragon::Skills::Fluids.approach_waypoint(from, to, max_leg: 16, max_drop: 8)
      wp.should eq(RosegoldDragon::Nav::BlockPos.new(16, 64, 0))
    end
  end

  describe ".order_source_candidates" do
    it "orders by distance and prefers sources with air directly above" do
      buried_close = RosegoldDragon::Skills::Fluids::SourceCandidate.new(
        RosegoldDragon::Nav::BlockPos.new(2, 64, 0),
        air_above: false,
      )
      open_far = RosegoldDragon::Skills::Fluids::SourceCandidate.new(
        RosegoldDragon::Nav::BlockPos.new(12, 64, 0),
        air_above: true,
      )
      open_near = RosegoldDragon::Skills::Fluids::SourceCandidate.new(
        RosegoldDragon::Nav::BlockPos.new(6, 64, 0),
        air_above: true,
      )
      buried_far = RosegoldDragon::Skills::Fluids::SourceCandidate.new(
        RosegoldDragon::Nav::BlockPos.new(10, 64, 0),
        air_above: false,
      )

      ordered = RosegoldDragon::Skills::Fluids.order_source_candidates(
        [buried_far, buried_close, open_far, open_near],
        0.5, 64.0, 0.5,
      )
      ordered.map(&.pos).should eq([
        open_near.pos,
        open_far.pos,
        buried_close.pos,
        buried_far.pos,
      ])
    end
  end

  describe ".air_block? and .default_max_time_s" do
    it "identifies air blocks and sets higher timeout for lava" do
      RosegoldDragon::Skills::Fluids.air_block?("air").should be_true
      RosegoldDragon::Skills::Fluids.air_block?("minecraft:cave_air").should be_true
      RosegoldDragon::Skills::Fluids.air_block?("void_air").should be_true
      RosegoldDragon::Skills::Fluids.air_block?("stone").should be_false
      RosegoldDragon::Skills::Fluids.air_block?(nil).should be_false

      RosegoldDragon::Skills::Fluids.default_max_time_s("lava").should eq(240)
      RosegoldDragon::Skills::Fluids.default_max_time_s("minecraft:lava").should eq(240)
      RosegoldDragon::Skills::Fluids.default_max_time_s("water").should eq(60)
    end
  end

  describe ".stale_lava_waypoint?" do
    it "flags lava_pool as stale when navigated within 16 blocks and no source found" do
      wp = RosegoldDragon::Brain::Waypoint.new("lava_pool", "overworld", 100, 40, -50)
      RosegoldDragon::Skills::Fluids.stale_lava_waypoint?(wp, 102.0, 40.0, -48.0, 0, scan_radius: 16).should be_true
      RosegoldDragon::Skills::Fluids.stale_lava_waypoint?(wp, 102.0, 40.0, -48.0, 2, scan_radius: 16).should be_false
      RosegoldDragon::Skills::Fluids.stale_lava_waypoint?(wp, 140.0, 40.0, -48.0, 0, scan_radius: 16).should be_false
    end
  end

  describe ".blocking_blocks_on_ray" do
    it "returns empty for a clear ray" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 20)
      world.set(9, 22, -40, "lava")
      blockers = RosegoldDragon::Skills::Fluids.blocking_blocks_on_ray(
        world,
        9.3, 23.62, -41.3,
        RosegoldDragon::Nav::BlockPos.new(9, 22, -40),
      )
      blockers.should be_empty
    end

    it "returns a 1-block wall at eye level blocking the ray" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 20)
      world.set(9, 22, -40, "lava")
      world.set(9, 23, -41, "stone")
      blockers = RosegoldDragon::Skills::Fluids.blocking_blocks_on_ray(
        world,
        9.3, 23.62, -41.3,
        RosegoldDragon::Nav::BlockPos.new(9, 22, -40),
      )
      blockers.should eq([RosegoldDragon::Nav::BlockPos.new(9, 23, -41)])
    end

    it "excludes the target block itself even when solid" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 20)
      world.set(5, 23, 0, "stone")
      blockers = RosegoldDragon::Skills::Fluids.blocking_blocks_on_ray(
        world,
        2.5, 23.62, 0.5,
        RosegoldDragon::Nav::BlockPos.new(5, 23, 0),
      )
      blockers.should be_empty
    end
  end

  describe ".lava_beneath_column?" do
    it "returns true for direct lava at y-1" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 10)
      world.set(0, 19, 0, "lava")
      RosegoldDragon::Skills::Fluids.lava_beneath_column?(world, 0, 20, 0).should be_true
    end

    it "returns true for air at y-1 over lava at y-2" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 10)
      world.set(0, 19, 0, "air")
      world.set(0, 18, 0, "flowing_lava")
      RosegoldDragon::Skills::Fluids.lava_beneath_column?(world, 0, 20, 0).should be_true
    end

    it "returns false when solid stone at y-1 shields lava at y-2" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 10)
      world.set(0, 19, 0, "stone")
      world.set(0, 18, 0, "lava")
      RosegoldDragon::Skills::Fluids.lava_beneath_column?(world, 0, 20, 0).should be_false
    end
  end
end
