require "../spec_helper"

describe "M2 Mining, Fluids, Nether, Blaze, and Crafting helpers" do
  it "detects lava on any face and water above in Mining.peek_dig" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    target = RosegoldDragon::Nav::BlockPos.new(5, 20, 5)
    world.set(target, "iron_ore")
    RosegoldDragon::Skills::Mining.peek_dig(world, target).safe.should be_true

    world.set(5, 20, 6, "lava")
    res_lava = RosegoldDragon::Skills::Mining.peek_dig(world, target)
    res_lava.safe.should be_false
    res_lava.hazard_block.should eq("lava")

    world.set(5, 20, 6, "stone")
    world.set(5, 21, 5, "water")
    res_water = RosegoldDragon::Skills::Mining.peek_dig(world, target)
    res_water.safe.should be_false
    res_water.hazard_block.should eq("water")

    world.set(target, "bedrock")
    RosegoldDragon::Skills::Mining.peek_dig(world, target).safe.should be_false
  end

  it "never allows straight-down digging in staircase_step_safe?" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    feet = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    RosegoldDragon::Skills::Mining.staircase_step_safe?(world, feet, 0, 0).should be_false
    RosegoldDragon::Skills::Mining.staircase_step_safe?(world, feet, 1, 0).should be_true
  end

  it "identifies fluid source blocks strictly by level=0" do
    RosegoldDragon::Skills::Fluids.source_block?("lava", {"level" => "0"}, "lava").should be_true
    RosegoldDragon::Skills::Fluids.source_block?("lava", {"level" => "3"}, "lava").should be_false
    RosegoldDragon::Skills::Fluids.source_block?("minecraft:water", {"level" => "0"}, "water").should be_true
  end

  it "includes distance-1 and diagonal shore stand offsets ordered nearest first" do
    offsets = RosegoldDragon::Skills::Fluids::SHORE_STAND_OFFSETS
    offsets.should_not contain({0, 0, 0})

    [
      {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
      {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
      {1, 0, 1}, {-1, 0, 1}, {1, 0, -1}, {-1, 0, -1},
    ].each do |offset|
      offsets.should contain(offset)
    end

    idx_d1 = offsets.index!({1, 0, 0})
    idx_d2 = offsets.index!({2, 0, 0})
    idx_d3 = offsets.index!({3, 0, 0})
    (idx_d1 < idx_d2 && idx_d2 < idx_d3).should be_true
  end

  it "scans fortress, nearby spawner, and bastion on InMemoryWorldView" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60, min_y: 0, max_y: 127, ground_block: "netherrack")
    world.set(10, 62, 5, "nether_bricks")
    world.set(14, 63, 5, "spawner")
    world.set(-8, 61, -4, "gilded_blackstone")

    scan = RosegoldDragon::Skills::Nether.scan_fortress_view(world, RosegoldDragon::Nav::BlockPos.new(0, 62, 0), radius: 18)
    scan.fortress_pos.should eq(RosegoldDragon::Nav::BlockPos.new(10, 62, 5))
    scan.spawner_pos.should eq(RosegoldDragon::Nav::BlockPos.new(14, 63, 5))
    scan.bastion_pos.should eq(RosegoldDragon::Nav::BlockPos.new(-8, 61, -4))

    # Isolated spawner far from nether_bricks should not be reported as fortress spawner.
    world2 = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60, min_y: 0, max_y: 127, ground_block: "netherrack")
    world2.set(2, 62, 2, "spawner")
    scan2 = RosegoldDragon::Skills::Nether.scan_fortress_view(world2, RosegoldDragon::Nav::BlockPos.new(0, 62, 0), radius: 10)
    scan2.fortress_pos.should be_nil
    scan2.spawner_pos.should be_nil
  end

  it "detects lava around tunnel steps and rotates directions clockwise" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60, min_y: 0, max_y: 127, ground_block: "netherrack")
    world.set(0, 61, -5, "lava")
    hits = RosegoldDragon::Skills::Nether.tunnel_peek_lava(world, RosegoldDragon::Nav::BlockPos.new(0, 60, -5))
    hits.should eq([RosegoldDragon::Nav::BlockPos.new(0, 61, -5)])
    RosegoldDragon::Skills::Nether.rotate_clockwise("north").should eq("east")
    RosegoldDragon::Skills::Nether.rotate_clockwise("west").should eq("north")
  end

  it "checks Blaze.fight preconditions" do
    good = {"cooked_beef" => 5, "iron_sword" => 1, "cobblestone" => 24}
    RosegoldDragon::Skills::Blaze.check_preconditions(16.0, good).should be_nil
    RosegoldDragon::Skills::Blaze.check_preconditions(10.0, good).should_not be_nil
    RosegoldDragon::Skills::Blaze.check_preconditions(16.0, {"iron_sword" => 1, "cobblestone" => 24}).should_not be_nil
    RosegoldDragon::Skills::Blaze.check_preconditions(16.0, {"cooked_beef" => 5, "cobblestone" => 24}).should_not be_nil
    RosegoldDragon::Skills::Blaze.check_preconditions(16.0, {"cooked_beef" => 5, "iron_sword" => 1, "cobblestone" => 4}).should_not be_nil
  end

  it "provides crafting patterns for all M2 kit recipes" do
    inv = {"oak_planks" => 1, "spruce_planks" => 8, "coal" => 4}
    RosegoldDragon::Skills::Craft.pattern_for("iron_pickaxe", inv).should_not be_nil
    RosegoldDragon::Skills::Craft.pattern_for("bucket", inv).should_not be_nil
    RosegoldDragon::Skills::Craft.pattern_for("flint_and_steel", inv).should_not be_nil
    RosegoldDragon::Skills::Craft.pattern_for("iron_sword", inv).should_not be_nil
    RosegoldDragon::Skills::Craft.pattern_for("torch", inv).should_not be_nil

    shield_pat = RosegoldDragon::Skills::Craft.pattern_for("shield", inv).not_nil!
    shield_pat[0][0].should eq("spruce_planks")
    shield_pat[0][1].should eq("iron_ingot")
  end

  it "computes staircase seal positions behind a descending step" do
    feet = RosegoldDragon::Nav::BlockPos.new(10, 62, 5)
    positions = RosegoldDragon::Skills::Build.staircase_seal_positions(feet, 1, 0)
    positions.should eq([
      RosegoldDragon::Nav::BlockPos.new(9, 63, 5),
      RosegoldDragon::Nav::BlockPos.new(9, 64, 5),
    ])
  end

  it "reports missing crafting ingredients and counts" do
    missing = RosegoldDragon::Skills::Craft.missing_ingredients("furnace", 1, {"cobblestone" => 7})
    missing["cobblestone"].should eq({7, 8})
    RosegoldDragon::Skills::Craft.format_missing_summary("furnace", missing).should eq("Cannot craft furnace: missing cobblestone (have 7, need 8)")

    none_missing = RosegoldDragon::Skills::Craft.missing_ingredients("furnace", 1, {"cobblestone" => 8})
    none_missing.empty?.should be_true
  end

  it "prefers dirt over cobblestone and respects reserved cobblestone in best_disposable_scaffold" do
    inv_both = {"dirt" => 3, "cobblestone" => 8}
    RosegoldDragon::Skills::InventoryMgr.best_disposable_scaffold(inv_both, reserve_cobble: 8).should eq("dirt")

    inv_cobble_only = {"cobblestone" => 8}
    RosegoldDragon::Skills::InventoryMgr.best_disposable_scaffold(inv_cobble_only, reserve_cobble: 8).should be_nil
    RosegoldDragon::Skills::InventoryMgr.best_disposable_scaffold(inv_cobble_only, reserve_cobble: 7).should eq("cobblestone")
  end

  it "rejects water on all six faces in Mining.peek_dig and staircase_step_safe?" do
    target = RosegoldDragon::Nav::BlockPos.new(5, 20, 5)
    RosegoldDragon::Skills::Mining::FACE_OFFSETS.each do |dx, dy, dz|
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      world.set(target, "iron_ore")
      world.set(target.plus(dx, dy, dz), "water")
      res = RosegoldDragon::Skills::Mining.peek_dig(world, target)
      res.safe.should be_false
      res.hazard_block.should eq("water")
    end

    feet = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
    w_water_cell = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    w_water_cell.set(1, 64, 0, "water")
    RosegoldDragon::Skills::Mining.staircase_step_safe?(w_water_cell, feet, 1, 0).should be_false

    w_water_floor = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    w_water_floor.set(1, 62, 0, "water")
    RosegoldDragon::Skills::Mining.staircase_step_safe?(w_water_floor, feet, 1, 0).should be_false

    w_water_ceil = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    w_water_ceil.set(1, 66, 0, "water")
    RosegoldDragon::Skills::Mining.staircase_step_safe?(w_water_ceil, feet, 1, 0).should be_false

    RosegoldDragon::Skills::Mining.safe_collected_count(6, 0).should eq(0)
    RosegoldDragon::Skills::Mining.safe_collected_count(2, 7).should eq(5)

    RosegoldDragon::Skills::Mining.target_y("lava_search", 64).should eq(-50)
    RosegoldDragon::Skills::Mining.ore_blocks("lava_search").should be_empty
    RosegoldDragon::Skills::Mining.has_required_pickaxe?("lava_search", {"iron_pickaxe" => 1}).should be_true
    RosegoldDragon::Skills::Mining.has_required_pickaxe?("lava_search", {"wooden_pickaxe" => 1}).should be_false
  end

  it "detects blocked lava_search cycles at 8 rotations regardless of blocks_dug" do
    RosegoldDragon::Skills::Mining.lava_search_blocked_cycles_exceeded?(0, 0).should be_false
    RosegoldDragon::Skills::Mining.lava_search_blocked_cycles_exceeded?(7, 0).should be_false
    RosegoldDragon::Skills::Mining.lava_search_blocked_cycles_exceeded?(8, 0).should be_true
    RosegoldDragon::Skills::Mining.lava_search_blocked_cycles_exceeded?(7, 12).should be_false
    RosegoldDragon::Skills::Mining.lava_search_blocked_cycles_exceeded?(8, 12).should be_true
    RosegoldDragon::Skills::Mining.lava_search_blocked_cycles_exceeded?(12, 5).should be_true
  end

  it "resolves stick/planks, wood deficits, duplicate stations, mixed planks, and smelt fuel" do
    RosegoldDragon::Skills::Craft.resolve_item_name("sticks", {} of String => Int32).should eq("stick")
    RosegoldDragon::Skills::Craft.resolve_item_name("planks", {"birch_log" => 1}).should eq("birch_planks")
    RosegoldDragon::Skills::Craft.pattern_for("stick", {"oak_planks" => 2}).should_not be_nil
    RosegoldDragon::Skills::Craft.pattern_for("planks", {"oak_log" => 1}).should_not be_nil

    RosegoldDragon::Skills::Craft.logs_needed_for("iron_pickaxe", 1, {"iron_ingot" => 3}).should eq(1)
    RosegoldDragon::Skills::Craft.logs_needed_for("iron_pickaxe", 1, {"iron_ingot" => 3, "oak_planks" => 2}).should eq(0)
    RosegoldDragon::Skills::Craft.logs_needed_for("shield", 1, {"iron_ingot" => 1, "oak_planks" => 4}).should eq(1)
    RosegoldDragon::Skills::Craft.logs_needed_for("iron_pickaxe", 1, {"iron_ingot" => 3, "stick" => 2}, needs_table_wood: true).should eq(1)

    RosegoldDragon::Skills::Craft.duplicate_station_held?("crafting_table", {"crafting_table" => 1}).should be_true
    RosegoldDragon::Skills::Craft.duplicate_station_held?("furnace", {"furnace" => 1}).should be_true
    RosegoldDragon::Skills::Craft.duplicate_station_held?("furnace", {"crafting_table" => 1}).should be_false

    mixed_missing = RosegoldDragon::Skills::Craft.missing_ingredients("crafting_table", 1, {"oak_planks" => 2, "birch_planks" => 2})
    mixed_missing.empty?.should be_true

    RosegoldDragon::Skills::Smelt.has_fuel?({} of String => Int32).should be_false
    RosegoldDragon::Skills::Smelt.has_fuel?({"stick" => 1}).should be_false
    RosegoldDragon::Skills::Smelt.has_fuel?({"stick" => 2}).should be_true
    RosegoldDragon::Skills::Smelt.has_fuel?({"coal" => 1}).should be_true
    RosegoldDragon::Skills::Smelt.has_fuel?({"oak_log" => 1}).should be_true
    RosegoldDragon::Skills::Smelt.has_fuel?({"birch_planks" => 1}).should be_true
    RosegoldDragon::Skills::Smelt.pick_fuel({"stick" => 1}, "stick").should be_nil
  end
end
