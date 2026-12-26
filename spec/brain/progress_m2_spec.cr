require "../spec_helper"

private def base_m2_inv : Hash(String, Int32)
  {
    "crafting_table" => 1,
    "furnace"        => 1,
    "stone_pickaxe"  => 1,
    "stone_sword"    => 1,
    "cooked_beef"    => 10,
  }
end

describe RosegoldDragon::Brain::ProgressM2 do
  it "evaluates S0 base kit and falls back to explore" do
    mem = RosegoldDragon::Brain::Memory.new
    res = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S0BaseKit)
    res.phase.should eq("m2.s0_base_kit")
    res.recommended.should contain("gather_blocks")
    res.fallback.should contain("explore")
    res.progress.size.should be <= 12
    res.complete_m2.should be_false
  end

  it "evaluates S1 iron mining and smelting" do
    mem = RosegoldDragon::Brain::Memory.new
    mine_res = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:overworld", mem)
    mine_res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    mine_res.recommended.should contain("mine_ore")
    mine_res.fallback.should contain("explore")
    mine_res.progress.size.should be <= 12

    smelt_inv = base_m2_inv.merge({"raw_iron" => 7})
    smelt_res = RosegoldDragon::Brain::ProgressM2.evaluate(smelt_inv, "minecraft:overworld", mem)
    smelt_res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    smelt_res.recommended.should contain("smelt_item")
    smelt_res.recommended.should contain("raw_iron")
  end

  it "evaluates S2 kit without regressing after spending iron ingots" do
    mem = RosegoldDragon::Brain::Memory.new
    inv = base_m2_inv.merge({"iron_pickaxe" => 1, "bucket" => 1, "iron_ingot" => 1, "cobblestone" => 10})
    res = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S2Kit)
    res.recommended.should contain("gravel")
    res.fallback.should contain("explore")
    res.progress.size.should be <= 12

    inv_with_flint = inv.merge({"flint" => 1})
    res_flint = RosegoldDragon::Brain::ProgressM2.evaluate(inv_with_flint, "minecraft:overworld", mem)
    res_flint.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S2Kit)
    res_flint.recommended.should contain("flint_and_steel")
  end

  it "evaluates S3 portal building and switches fallback when obsidian is nearby" do
    mem = RosegoldDragon::Brain::Memory.new
    inv = base_m2_inv.merge({
      "iron_pickaxe"    => 1,
      "bucket"          => 1,
      "flint_and_steel" => 1,
      "cobblestone"     => 40,
    })
    res = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
    res.recommended.should contain("build_portal")
    res.fallback.should contain("explore")
    res.progress.size.should be <= 12

    flags = RosegoldDragon::Brain::ProgressM2::Flags.new(nearby_obsidian: true)
    res_ruined = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, flags)
    res_ruined.fallback.should contain("repair")
  end

  it "evaluates S4 enter portal with home_portal fallback coordinates" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("home_portal", "overworld", 12, 64, -8)
    inv = base_m2_inv.merge({
      "iron_pickaxe"    => 1,
      "bucket"          => 1,
      "flint_and_steel" => 1,
      "cobblestone"     => 40,
    })
    flags = RosegoldDragon::Brain::ProgressM2::Flags.new(portal_lit: true)
    res = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, flags)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S4Enter)
    res.recommended.should contain("enter_portal")
    res.fallback.should contain("12")
    res.progress.size.should be <= 12
  end

  it "evaluates S5 fortress search and rotates clockwise after 4 legs" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("nether_portal", "the_nether", 2, 60, -1)
    flags = RosegoldDragon::Brain::ProgressM2::Flags.new(nether_dir_index: 0, nether_legs_in_dir: 0)
    res = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:the_nether", mem, flags)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S5Fortress)
    res.recommended.should contain("north")
    res.fallback.should contain("east")
    res.progress.size.should be <= 12

    flags_rot = RosegoldDragon::Brain::ProgressM2::Flags.new(nether_dir_index: 0, nether_legs_in_dir: 4)
    res_rot = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:the_nether", mem, flags_rot)
    res_rot.recommended.should contain("east")
    res_rot.fallback.should contain("south")
  end

  it "evaluates S6 blaze rods fight" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("fortress", "the_nether", 120, 65, -40)
    inv = base_m2_inv.merge({"blaze_rod" => 2})
    res = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:the_nether", mem)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S6Rods)
    res.recommended.should contain("fight_blazes")
    res.recommended.should contain("4")
    res.fallback.should contain("retreat")
    res.progress.size.should be <= 12
    res.complete_m2.should be_false
  end

  it "evaluates S7 pearls once 6 blaze rods are held after entering the Nether" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("fortress", "the_nether", 120, 65, -40)
    inv = base_m2_inv.merge({"blaze_rod" => 6, "ender_pearl" => 3})
    res = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:the_nether", mem)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S7Pearls)
    res.recommended.should contain("enderman")
    res.fallback.should contain("gold")
    res.complete_m2.should be_true
    res.progress.size.should be <= 12
  end
end
