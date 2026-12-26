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
end
