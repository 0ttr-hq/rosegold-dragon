require "../spec_helper"

describe RosegoldDragon::Skills::Portal do
  describe ".plan" do
    it "plans a 4x5 frame without corners in the exact build order with backing wall" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      anchor = RosegoldDragon::Nav::BlockPos.new(10, 64, 20)
      plan = RosegoldDragon::Skills::Portal.plan(world, anchor, :north)

      plan.frame_cells.size.should eq(10)
      plan.interior_cells.size.should eq(6)
      plan.backing_cells.size.should eq(20)

      # Exact order: bottom row, left col bottom->top, right col bottom->top, top row
      expected_frame = [
        RosegoldDragon::Nav::BlockPos.new(11, 64, 20),
        RosegoldDragon::Nav::BlockPos.new(12, 64, 20),
        RosegoldDragon::Nav::BlockPos.new(10, 65, 20),
        RosegoldDragon::Nav::BlockPos.new(10, 66, 20),
        RosegoldDragon::Nav::BlockPos.new(10, 67, 20),
        RosegoldDragon::Nav::BlockPos.new(13, 65, 20),
        RosegoldDragon::Nav::BlockPos.new(13, 66, 20),
        RosegoldDragon::Nav::BlockPos.new(13, 67, 20),
        RosegoldDragon::Nav::BlockPos.new(11, 68, 20),
        RosegoldDragon::Nav::BlockPos.new(12, 68, 20),
      ]
      plan.frame_cells.should eq(expected_frame)

      backing_steps = plan.steps.select { |s| s.kind == RosegoldDragon::Skills::Portal::StepKind::BuildBacking }
      frame_steps = plan.steps.select { |s| s.kind == RosegoldDragon::Skills::Portal::StepKind::PlaceFrame }
      light_steps = plan.steps.select { |s| s.kind == RosegoldDragon::Skills::Portal::StepKind::LightPortal }

      backing_steps.size.should eq(20)
      frame_steps.size.should eq(10)
      light_steps.size.should eq(1)
      backing_steps.first.pos.z.should eq(21) # 1 block behind north-facing frame
    end

    it "skips existing obsidian cells and emits clear steps for blocked interior" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      anchor = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
      world.set(1, 64, 0, "obsidian")
      world.set(2, 64, 0, "obsidian")
      world.set(1, 65, 0, "netherrack")
      world.set(0, 64, 1, "stone")

      plan = RosegoldDragon::Skills::Portal.plan(world, anchor, :north)
      frame_steps = plan.steps.select { |s| s.kind == RosegoldDragon::Skills::Portal::StepKind::PlaceFrame }
      clear_steps = plan.steps.select { |s| s.kind == RosegoldDragon::Skills::Portal::StepKind::ClearInterior }
      backing_steps = plan.steps.select { |s| s.kind == RosegoldDragon::Skills::Portal::StepKind::BuildBacking }

      frame_steps.size.should eq(8)
      clear_steps.size.should eq(1)
      clear_steps.first.pos.should eq(RosegoldDragon::Nav::BlockPos.new(1, 65, 0))
      backing_steps.size.should eq(19)
    end
  end

  describe ".choose_method" do
    it "chooses repair, mine, cast, or nil in priority order" do
      RosegoldDragon::Skills::Portal.choose_method({"bucket" => 1}, 4, true).should eq(:repair)
      RosegoldDragon::Skills::Portal.choose_method({"diamond_pickaxe" => 1, "obsidian" => 10}, 0, false).should eq(:mine)
      RosegoldDragon::Skills::Portal.choose_method({"bucket" => 1}, 0, true).should eq(:cast)
      RosegoldDragon::Skills::Portal.choose_method({"cobblestone" => 64}, 0, false).should be_nil
      RosegoldDragon::Skills::Portal.choose_method({} of String => Int32, 0, false, requested: "cast").should eq(:cast)
    end
  end

  describe ".cast_bucket_plan" do
    it "dumps water first when the single bucket holds water" do
      RosegoldDragon::Skills::Portal.cast_bucket_plan(0, 1, 0).should eq(:dump_water_first)
    end

    it "collects lava when an empty bucket is available" do
      RosegoldDragon::Skills::Portal.cast_bucket_plan(1, 0, 0).should eq(:collect_lava)
      RosegoldDragon::Skills::Portal.cast_bucket_plan(1, 1, 0).should eq(:collect_lava)
    end

    it "is ready whenever a lava bucket is already held" do
      RosegoldDragon::Skills::Portal.cast_bucket_plan(0, 0, 1).should eq(:ready)
      RosegoldDragon::Skills::Portal.cast_bucket_plan(0, 1, 1).should eq(:ready)
      RosegoldDragon::Skills::Portal.cast_bucket_plan(1, 0, 1).should eq(:ready)
    end

    it "reports no_bucket when no buckets are held" do
      RosegoldDragon::Skills::Portal.cast_bucket_plan(0, 0, 0).should eq(:no_bucket)
    end
  end

  describe ".find_cast_site" do
    it "finds a flat 4x1 strip near a lava pool" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      world.set(0, 63, 0, "lava")
      site = RosegoldDragon::Skills::Portal.find_cast_site(world, RosegoldDragon::Nav::BlockPos.new(0, 64, 0), radius: 8)
      site.should_not be_nil
    end

    it "finds a site at a different y level than the lava source" do
      # Lava at y=47 in a cave, floor at y=50 (3 blocks above lava)
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: -1)
      world.set(0, 47, 0, "lava")
      # Build a floor at y=49 (3 above lava) with 5 blocks of air above
      (3..6).each do |dx|
        world.set(dx, 49, 5, "stone") # floor
      end
      site = RosegoldDragon::Skills::Portal.find_cast_site(
        world,
        RosegoldDragon::Nav::BlockPos.new(0, 47, 0),
        radius: 8,
      )
      site.should_not be_nil
      if s = site
        anchor, _facing = s
        anchor.y.should eq(50) # floor y + 1
      end
    end
  end

  describe ".cast_stand_positions" do
    it "returns front-side solid stands within reach and never includes the cell itself" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      cell = RosegoldDragon::Nav::BlockPos.new(10, 64, 20)
      # Build backing wall behind north-facing portal (z = 21)
      (9..13).each do |x|
        (64..68).each { |y| world.set(x, y, 21, "cobblestone") }
      end

      stands = RosegoldDragon::Skills::Portal.cast_stand_positions(world, cell, :north)
      stands.should_not be_empty
      stands.should_not contain(cell)

      stands.each do |stand|
        # North facing has back=+Z, so front is -Z (stand.z < cell.z).
        stand.z.should be < cell.z
        stand.plus(0, 1, 0).should_not eq(cell)
        world.solid?(stand.plus(0, -1, 0)).should be_true
        world.passable?(stand).should be_true
        world.passable?(stand.plus(0, 1, 0)).should be_true

        dx = (cell.x + 0.5) - (stand.x + 0.5)
        dy = (cell.y + 0.5) - (stand.y + 1.62)
        dz = (cell.z + 0.5) - (stand.z + 0.5)
        Math.sqrt(dx * dx + dy * dy + dz * dz).should be <= 4.2
      end

      # Closest unobstructed front stand is directly in front at (10, 64, 19).
      stands.first.should eq(RosegoldDragon::Nav::BlockPos.new(10, 64, 19))
    end

    it "prefers stands with unobstructed line-of-sight over blocked stands" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      cell = RosegoldDragon::Nav::BlockPos.new(10, 65, 20)
      # Put a pillar directly in front of the cell at (10, 64..66, 19) blocking (10, 64, 18).
      world.set(10, 64, 19, "stone")
      world.set(10, 65, 19, "stone")
      world.set(10, 66, 19, "stone")

      stands = RosegoldDragon::Skills::Portal.cast_stand_positions(world, cell, :north)
      stands.should_not be_empty

      best = stands.first
      blockers = RosegoldDragon::Skills::Fluids.blocking_blocks_on_ray(
        world,
        best.x + 0.5,
        best.y + 1.62,
        best.z + 0.5,
        cell,
      )
      blockers.should be_empty
    end

    it "handles elevated cells above ground level" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      # Cell at y = 67 (3 blocks above ground_y + 1 = 64)
      cell = RosegoldDragon::Nav::BlockPos.new(10, 67, 20)

      stands = RosegoldDragon::Skills::Portal.cast_stand_positions(world, cell, :east)
      stands.should_not be_empty
      stands.each do |stand|
        # East facing has back=-X, so front is +X (stand.x > cell.x).
        stand.x.should be > cell.x
        stand.y.should eq(64)
      end
      stands.first.should eq(RosegoldDragon::Nav::BlockPos.new(11, 64, 20))
    end

    it "excludes stands on or in hazards" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      cell = RosegoldDragon::Nav::BlockPos.new(10, 64, 20)
      world.set(10, 63, 19, "magma_block")
      world.set(10, 64, 18, "lava")

      stands = RosegoldDragon::Skills::Portal.cast_stand_positions(world, cell, :north)
      stands.should_not contain(RosegoldDragon::Nav::BlockPos.new(10, 64, 19))
      stands.should_not contain(RosegoldDragon::Nav::BlockPos.new(10, 64, 18))
    end
  end

  describe ".extract_failed_source_pos and .cast_repairable_failure?" do
    it "extracts failed lava positions from target or pos details" do
      pos_details = {
        "pos" => JSON::Any.new({
          "x" => JSON::Any.new(12_i64),
          "y" => JSON::Any.new(-40_i64),
          "z" => JSON::Any.new(7_i64),
        }),
      }
      RosegoldDragon::Skills::Portal.extract_failed_source_pos(pos_details).should eq(
        RosegoldDragon::Nav::BlockPos.new(12, -40, 7)
      )

      target_details = {
        "target" => JSON::Any.new({
          "x" => JSON::Any.new(-3_i64),
          "y" => JSON::Any.new(11_i64),
          "z" => JSON::Any.new(99_i64),
        }),
      }
      RosegoldDragon::Skills::Portal.extract_failed_source_pos(target_details).should eq(
        RosegoldDragon::Nav::BlockPos.new(-3, 11, 99)
      )

      RosegoldDragon::Skills::Portal.extract_failed_source_pos({} of String => JSON::Any).should be_nil
    end

    it "identifies cobblestone and stone cast failures as repairable" do
      RosegoldDragon::Skills::Portal.cast_repairable_failure?("cast_made_cobblestone").should be_true
      RosegoldDragon::Skills::Portal.cast_repairable_failure?("cast_made_stone").should be_true
      RosegoldDragon::Skills::Portal.cast_repairable_failure?("lava_collect_failed:no_path").should be_false
      RosegoldDragon::Skills::Portal.cast_repairable_failure?("timeout").should be_false
    end
  end
end
