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
end
