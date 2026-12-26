require "../spec_helper"

describe RosegoldDragon::Skills::Gather do
  it "excludes failed targets and skips blocks under stations or feet column" do
    c_failed = RosegoldDragon::Skills::Gather::CandidateBlock.new("stone", RosegoldDragon::Nav::BlockPos.new(1, 64, 0))
    c_station = RosegoldDragon::Skills::Gather::CandidateBlock.new("cobblestone", RosegoldDragon::Nav::BlockPos.new(1, 63, 1), under_station: true)
    c_feet = RosegoldDragon::Skills::Gather::CandidateBlock.new("stone", RosegoldDragon::Nav::BlockPos.new(0, 63, 0), under_feet_column: true)
    c_good = RosegoldDragon::Skills::Gather::CandidateBlock.new("stone", RosegoldDragon::Nav::BlockPos.new(3, 64, 0))

    failed = Set{RosegoldDragon::Nav::BlockPos.new(1, 64, 0)}
    result = RosegoldDragon::Skills::Gather.filter_and_sort_candidates(
      [c_failed, c_station, c_feet, c_good],
      0.5, 64.0, 0.5,
      failed,
    )

    result.map(&.pos).should eq([RosegoldDragon::Nav::BlockPos.new(3, 64, 0)])

    fallback_res = RosegoldDragon::Skills::Gather.filter_and_sort_candidates(
      [c_station, c_feet],
      0.5, 64.0, 0.5,
      Set(RosegoldDragon::Nav::BlockPos).new,
    )
    fallback_res.map(&.pos).should eq([RosegoldDragon::Nav::BlockPos.new(0, 63, 0)])
  end

  it "detects blocking blocks along line of sight and returns nil when clear" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    target = RosegoldDragon::Nav::BlockPos.new(3, 64, 0)
    world.set(target, "stone")

    RosegoldDragon::Skills::Gather.first_blocking_block(world, 0.5, 65.6, 0.5, target).should be_nil

    blocker = RosegoldDragon::Nav::BlockPos.new(1, 65, 0)
    world.set(blocker, "crafting_table")
    RosegoldDragon::Skills::Gather.first_blocking_block(world, 0.5, 65.6, 0.5, target).should eq(blocker)
  end

  it "clamps negative collected counts to 0" do
    RosegoldDragon::Skills::Gather.safe_collected_count(1, 0).should eq(0)
    RosegoldDragon::Skills::Gather.safe_collected_count(5, 8).should eq(3)
    RosegoldDragon::Skills::Gather.safe_collected_count(2, 2).should eq(0)
  end

  it "maps coal to ore blocks and rejects non-block items with tool hints" do
    coal = RosegoldDragon::Skills::Gather.resolve_target("coal")
    coal.ok.should be_true
    coal.search_blocks.should eq(["coal_ore", "deepslate_coal_ore"])
    coal.inv_key.should eq("coal")
    coal.needs_pickaxe.should be_true

    stick = RosegoldDragon::Skills::Gather.resolve_target("stick")
    stick.ok.should be_false
    stick.error.not_nil!.should contain("craft_item")

    planks = RosegoldDragon::Skills::Gather.resolve_target("planks")
    planks.ok.should be_false
    planks.error.not_nil!.should contain("craft_item")

    ingot = RosegoldDragon::Skills::Gather.resolve_target("iron_ingot")
    ingot.ok.should be_false
    ingot.error.not_nil!.should contain("smelt_item")

    raw_iron = RosegoldDragon::Skills::Gather.resolve_target("raw_iron")
    raw_iron.ok.should be_false
    raw_iron.error.not_nil!.should contain("mine_ore")

    rod = RosegoldDragon::Skills::Gather.resolve_target("blaze_rod")
    rod.ok.should be_false
    rod.error.not_nil!.should contain("fight_blazes")

    wb = RosegoldDragon::Skills::Gather.resolve_target("water_bucket")
    wb.ok.should be_false
    wb.error.not_nil!.should contain("collect_fluid")

    ["water", "lava", "flowing_water", "flowing_lava"].each do |fluid|
      res = RosegoldDragon::Skills::Gather.resolve_target(fluid)
      res.ok.should be_false
      res.error.should eq("#{fluid} is a fluid: call collect_fluid")
    end

    mc_lava = RosegoldDragon::Skills::Gather.resolve_target("minecraft:lava")
    mc_lava.ok.should be_false
    mc_lava.error.should eq("lava is a fluid: call collect_fluid")

    flint = RosegoldDragon::Skills::Gather.resolve_target("flint")
    flint.ok.should be_false
    flint.error.not_nil!.should contain("gravel")
  end

  it "detects water-adjacent candidates and prefers dry blocks over wet ones" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    dry_pos = RosegoldDragon::Nav::BlockPos.new(5, 64, 5)
    world.set(dry_pos, "gravel")
    RosegoldDragon::Skills::Gather.water_adjacent_candidate?(world, dry_pos).should be_false

    wet_pos = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    world.set(wet_pos, "gravel")
    world.set(1, 64, 0, "water")
    RosegoldDragon::Skills::Gather.water_adjacent_candidate?(world, wet_pos).should be_true

    c_wet = RosegoldDragon::Skills::Gather::CandidateBlock.new("gravel", wet_pos, water_adjacent: true)
    c_dry = RosegoldDragon::Skills::Gather::CandidateBlock.new("gravel", dry_pos, water_adjacent: false)
    filtered = RosegoldDragon::Skills::Gather.filter_and_sort_candidates(
      [c_wet, c_dry],
      0.5, 64.0, 0.5,
      Set(RosegoldDragon::Nav::BlockPos).new,
    )
    filtered.first.pos.should eq(dry_pos)

    only_wet = RosegoldDragon::Skills::Gather.filter_and_sort_candidates(
      [c_wet],
      0.5, 64.0, 0.5,
      Set(RosegoldDragon::Nav::BlockPos).new,
    )
    only_wet.first.pos.should eq(wet_pos)
  end
end
