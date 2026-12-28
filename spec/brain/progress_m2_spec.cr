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

    smelt_inv = base_m2_inv.merge({"raw_iron" => 7, "coal" => 2})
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

  it "evaluates S3 portal building only when a method works and switches fallback when obsidian is nearby" do
    mem = RosegoldDragon::Brain::Memory.new
    inv = base_m2_inv.merge({
      "iron_pickaxe"    => 1,
      "bucket"          => 1,
      "flint_and_steel" => 1,
      "cobblestone"     => 40,
    })
    flags_lava = RosegoldDragon::Brain::ProgressM2::Flags.new(nearby_lava: true)
    res = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, flags_lava)
    res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
    res.recommended.should contain("build_portal")
    res.fallback.should contain("explore")
    res.progress.size.should be <= 12

    flags = RosegoldDragon::Brain::ProgressM2::Flags.new(nearby_obsidian: true)
    res_ruined = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, flags)
    res_ruined.recommended.should contain("build_portal")
    res_ruined.fallback.should contain("repair")
  end

  it "runs S3 lava search alternation when no lava and no obsidian is known" do
    mem = RosegoldDragon::Brain::Memory.new
    inv = base_m2_inv.merge({
      "iron_pickaxe"    => 1,
      "bucket"          => 1,
      "flint_and_steel" => 1,
      "cobblestone"     => 40,
    })

    # Day turns 0, 1 -> explore 64; turn 2 -> mine_ore lava_search; never build_portal or gather obsidian.
    [0, 1, 2, 3, 4, 5].each do |turn|
      flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
        time_of_day: 2_000_i64,
        explore_direction: "south",
        lava_search_turns: turn,
      )
      res = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, flags)
      res.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
      res.recommended.should_not contain("build_portal")
      res.recommended.should_not contain("obsidian")
      res.fallback.should_not contain("obsidian")
      if (turn + 1) % 3 == 0
        res.recommended.should eq("mine_ore {\"ore\": \"lava_search\", \"count\": 1}")
      else
        res.recommended.should eq("explore {\"distance\": 64, \"direction\": \"south\"}")
      end
    end

    # Always mine_ore lava_search at night when no lava/obsidian is known.
    night_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      time_of_day: 15_000_i64,
      lava_search_turns: 0,
    )
    res_night = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, night_flags)
    res_night.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
    res_night.recommended.should eq("mine_ore {\"ore\": \"lava_search\", \"count\": 1}")

    # With lava_pool in memory, recommends build_portal.
    mem_lava = RosegoldDragon::Brain::Memory.new
    mem_lava.set("lava_pool", "overworld", 40, 32, -18)
    res_mem = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem_lava)
    res_mem.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
    res_mem.recommended.should eq("build_portal {\"method\": \"auto\"}")

    # With 10+ obsidian in inventory, recommends build_portal.
    obs_inv = inv.merge({"obsidian" => 10})
    res_obs = RosegoldDragon::Brain::ProgressM2.evaluate(obs_inv, "minecraft:overworld", mem)
    res_obs.recommended.should eq("build_portal {\"method\": \"auto\"}")

    # Stagnation switch in S3 switches to lava search, never build_portal or gather obsidian.
    stag_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      nearby_lava: true,
      consecutive_same_rec: 3,
      explore_direction: "east",
    )
    res_stag = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem_lava, stag_flags)
    res_stag.recommended.should_not contain("build_portal")
    res_stag.recommended.should_not contain("obsidian")
    res_stag.recommended.should eq("explore {\"distance\": 64, \"direction\": \"south\"}")
    # Stagnation should clear the stale lava_pool waypoint so the bot
    # searches for lava in a new direction instead of looping.
    mem_lava.has?("lava_pool").should be_false

    stag_explore = RosegoldDragon::Brain::ProgressM2::Flags.new(
      consecutive_same_rec: 3,
      explore_direction: "east",
      lava_search_turns: 0,
    )
    res_stag_exp = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, stag_explore)
    res_stag_exp.recommended.should eq("mine_ore {\"ore\": \"lava_search\", \"count\": 1}")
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

  it "handles overworld night with modulo 24000, underground work, and shelter" do
    RosegoldDragon::Brain::ProgressM2.night_overworld?("minecraft:overworld", 13_000_i64).should be_true
    RosegoldDragon::Brain::ProgressM2.night_overworld?("minecraft:overworld", 37_000_i64).should be_true
    RosegoldDragon::Brain::ProgressM2.night_overworld?("minecraft:overworld", 23_500_i64).should be_false
    RosegoldDragon::Brain::ProgressM2.night_overworld?("minecraft:overworld", 24_500_i64).should be_false
    RosegoldDragon::Brain::ProgressM2.night_overworld?("minecraft:the_nether", 15_000_i64).should be_false

    mem = RosegoldDragon::Brain::Memory.new
    night_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(time_of_day: 37_000_i64, in_shelter: false)
    s0_logs = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, night_flags)
    s0_logs.recommended.should eq("build_shelter {}")

    shelter_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(time_of_day: 37_000_i64, in_shelter: true)
    s0_wait = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, shelter_flags)
    s0_wait.recommended.should contain("wait_or_unstuck")

    s1_iron = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:overworld", mem, night_flags)
    s1_iron.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    s1_iron.recommended.should contain("mine_ore")

    s0_cobble_inv = {"crafting_table" => 1, "wooden_pickaxe" => 1}
    s0_cobble = RosegoldDragon::Brain::ProgressM2.evaluate(s0_cobble_inv, "minecraft:overworld", mem, night_flags)
    s0_cobble.recommended.should contain("gather_blocks")
    s0_cobble.recommended.should contain("cobblestone")

    portal_inv = base_m2_inv.merge({"iron_pickaxe" => 1, "bucket" => 1, "flint_and_steel" => 1, "cobblestone" => 40})
    night_lava_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(time_of_day: 37_000_i64, in_shelter: false, nearby_lava: true)
    s3_night = RosegoldDragon::Brain::ProgressM2.evaluate(portal_inv, "minecraft:overworld", mem, night_lava_flags)
    s3_night.recommended.should contain("mine_ore")
    s3_night.recommended.should contain("lava_search")

    shelter_lava_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(time_of_day: 37_000_i64, in_shelter: true, nearby_lava: true)
    s3_sheltered = RosegoldDragon::Brain::ProgressM2.evaluate(portal_inv, "minecraft:overworld", mem, shelter_lava_flags)
    s3_sheltered.recommended.should contain("mine_ore")
    s3_sheltered.recommended.should contain("lava_search")

    day_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(time_of_day: 24_500_i64, nearby_lava: true)
    s3_day = RosegoldDragon::Brain::ProgressM2.evaluate(portal_inv, "minecraft:overworld", mem, day_flags)
    s3_day.recommended.should contain("build_portal")
  end

  it "recommends eat_food when low health with food, and avoids retreat loop without food" do
    mem = RosegoldDragon::Brain::Memory.new

    eat_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(health: 6.0, food_bar: 14)
    eat_res = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:overworld", mem, eat_flags)
    eat_res.recommended.should eq("eat_food {}")

    no_food_inv = base_m2_inv.reject { |k, _| k == "cooked_beef" }
    in_cover_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      health: 4.33,
      food_bar: 17,
      in_shelter: true,
      nearest_threat_dist: 4.0,
      nearby_passive_food: false,
      explore_direction: "south",
    )
    res_cover = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_inv, "minecraft:overworld", mem, in_cover_flags)
    res_cover.recommended.should_not contain("retreat")
    res_cover.recommended.should contain("explore")
    res_cover.recommended.should contain("south")

    hunt_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      health: 4.33,
      food_bar: 17,
      in_shelter: true,
      nearest_threat_dist: 4.0,
      nearby_passive_food: true,
    )
    res_hunt = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_inv, "minecraft:overworld", mem, hunt_flags)
    res_hunt.recommended.should contain("hunt_mobs")

    full_food_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      health: 4.33,
      food_bar: 18,
      in_shelter: true,
      nearest_threat_dist: 4.0,
    )
    res_work = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_inv, "minecraft:overworld", mem, full_food_flags)
    res_work.recommended.should contain("mine_ore")
  end

  it "retreats once during daytime when hostile is within 6 blocks and health < 10" do
    mem = RosegoldDragon::Brain::Memory.new
    no_food_inv = base_m2_inv.reject { |k, _| k == "cooked_beef" }

    exposed = RosegoldDragon::Brain::ProgressM2::Flags.new(health: 8.0, food_bar: 18, nearest_threat_dist: 5.0, in_shelter: false)
    res_retreat = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_inv, "minecraft:overworld", mem, exposed)
    res_retreat.recommended.should eq("retreat {\"to\": \"cover\"}")

    already_retreated = RosegoldDragon::Brain::ProgressM2::Flags.new(
      health: 8.0,
      food_bar: 18,
      nearest_threat_dist: 5.0,
      in_shelter: false,
      last_tool: "retreat",
    )
    res_resume = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_inv, "minecraft:overworld", mem, already_retreated)
    res_resume.recommended.should contain("mine_ore")
  end

  it "never repeats the same no-op tool twice" do
    mem = RosegoldDragon::Brain::Memory.new
    eat_noop = RosegoldDragon::Brain::ProgressM2::Flags.new(health: 6.0, food_bar: 14, last_tool: "eat_food", last_tool_noop: true)
    res_eat = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:overworld", mem, eat_noop)
    res_eat.recommended.should_not eq("eat_food {}")

    shelter_noop = RosegoldDragon::Brain::ProgressM2::Flags.new(time_of_day: 14_000_i64, in_shelter: false, last_tool: "build_shelter", last_tool_noop: true)
    res_shelter = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, shelter_noop)
    res_shelter.recommended.should_not eq("build_shelter {}")
  end

  it "recommends death recovery only within dim, distance, age, and attempt limits" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("death", "overworld", 10, 64, 10)

    ok_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(death_distance: 40.0, death_age_seconds: 120, death_recovery_attempts: 0)
    res_ok = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, ok_flags)
    res_ok.recommended.should eq("move_to {\"x\": 10, \"y\": 64, \"z\": 10}")

    far = RosegoldDragon::Brain::ProgressM2::Flags.new(death_distance: 85.0, death_age_seconds: 120, death_recovery_attempts: 0)
    RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, far).recommended.should_not contain("move_to")

    expired = RosegoldDragon::Brain::ProgressM2::Flags.new(death_distance: 40.0, death_age_seconds: 240, death_recovery_attempts: 0)
    RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, expired).recommended.should_not contain("move_to")

    exhausted = RosegoldDragon::Brain::ProgressM2::Flags.new(death_distance: 40.0, death_age_seconds: 120, death_recovery_attempts: 2)
    RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, exhausted).recommended.should_not contain("move_to")

    wrong_dim = RosegoldDragon::Brain::ProgressM2::Flags.new(death_distance: 20.0, death_age_seconds: 60, death_recovery_attempts: 0)
    RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:the_nether", mem, wrong_dim).recommended.should_not contain("move_to")
  end

  it "does not gate S1 on food, hunts opportunistically, and gates S4 portal entry on 6 food" do
    mem = RosegoldDragon::Brain::Memory.new
    no_food_kit = {"crafting_table" => 1, "furnace" => 1, "stone_pickaxe" => 1, "stone_sword" => 1}

    res_s1 = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_kit, "minecraft:overworld", mem)
    res_s1.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    res_s1.recommended.should contain("mine_ore")

    opp_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(nearby_passive_food: true)
    res_opp = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_kit, "minecraft:overworld", mem, opp_flags)
    res_opp.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    res_opp.recommended.should contain("hunt_mobs")

    s4_low_inv = no_food_kit.merge({"iron_pickaxe" => 1, "bucket" => 1, "flint_and_steel" => 1, "cobblestone" => 40, "cooked_beef" => 2})
    s4_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(portal_lit: true, explore_direction: "west")
    res_s4_low = RosegoldDragon::Brain::ProgressM2.evaluate(s4_low_inv, "minecraft:overworld", mem, s4_flags)
    res_s4_low.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S4Enter)
    res_s4_low.recommended.should eq("explore {\"distance\": 32, \"direction\": \"west\"}")

    s4_ready_inv = s4_low_inv.merge({"cooked_beef" => 6})
    res_s4_ready = RosegoldDragon::Brain::ProgressM2.evaluate(s4_ready_inv, "minecraft:overworld", mem, s4_flags)
    res_s4_ready.recommended.should eq("enter_portal {}")
  end

  it "switches after 6 identical stagnant recommendations and honors missing nearby stations" do
    mem = RosegoldDragon::Brain::Memory.new

    stagnant_s1 = RosegoldDragon::Brain::ProgressM2::Flags.new(consecutive_same_rec: 3, explore_direction: "east")
    res_stag = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:overworld", mem, stagnant_s1)
    res_stag.recommended.should eq("explore {\"distance\": 64, \"direction\": \"south\"}")

    no_food_inv = base_m2_inv.reject { |k, _| k == "cooked_beef" }
    stagnant_explore = RosegoldDragon::Brain::ProgressM2::Flags.new(
      health: 4.33,
      food_bar: 17,
      in_shelter: true,
      consecutive_same_rec: 3,
      explore_direction: "east",
    )
    res_to_iron = RosegoldDragon::Brain::ProgressM2.evaluate(no_food_inv, "minecraft:overworld", mem, stagnant_explore)
    res_to_iron.recommended.should contain("mine_ore")

    missing_table = {"furnace" => 1, "stone_pickaxe" => 1, "stone_sword" => 1, "oak_planks" => 4}
    res_table = RosegoldDragon::Brain::ProgressM2.evaluate(missing_table, "minecraft:overworld", mem, RosegoldDragon::Brain::ProgressM2::Flags.new(nearby_crafting_table: false))
    res_table.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S0BaseKit)
    res_table.recommended.should contain("crafting_table")

    missing_furnace = {"crafting_table" => 1, "stone_pickaxe" => 1, "stone_sword" => 1, "cobblestone" => 4}
    res_furnace = RosegoldDragon::Brain::ProgressM2.evaluate(missing_furnace, "minecraft:overworld", mem, RosegoldDragon::Brain::ProgressM2::Flags.new(nearby_furnace: false))
    res_furnace.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S0BaseKit)
    res_furnace.recommended.should contain("cobblestone")
  end

  it "adds a cobblestone margin of 4 in S0 and S2 requests" do
    mem = RosegoldDragon::Brain::Memory.new
    s0_inv = {"crafting_table" => 1, "wooden_pickaxe" => 1}
    s0_res = RosegoldDragon::Brain::ProgressM2.evaluate(s0_inv, "minecraft:overworld", mem)
    s0_res.recommended.should eq("gather_blocks {\"name\": \"cobblestone\", \"count\": 17}")

    s2_inv = base_m2_inv.merge({"iron_pickaxe" => 1, "bucket" => 1, "flint_and_steel" => 1, "cobblestone" => 10})
    s2_res = RosegoldDragon::Brain::ProgressM2.evaluate(s2_inv, "minecraft:overworld", mem)
    s2_res.recommended.should eq("gather_blocks {\"name\": \"cobblestone\", \"count\": 26}")
  end

  it "checks wood/stick prerequisites before crafting and fuel before smelting" do
    mem = RosegoldDragon::Brain::Memory.new

    no_sticks = base_m2_inv.merge({"iron_ingot" => 7})
    res_pick = RosegoldDragon::Brain::ProgressM2.evaluate(no_sticks, "minecraft:overworld", mem)
    res_pick.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S2Kit)
    res_pick.recommended.should eq("gather_blocks {\"name\": \"log\", \"count\": 4}")

    with_planks = no_sticks.merge({"oak_planks" => 2})
    res_pick_ok = RosegoldDragon::Brain::ProgressM2.evaluate(with_planks, "minecraft:overworld", mem)
    res_pick_ok.recommended.should eq("craft_item {\"item\": \"iron_pickaxe\"}")

    shield_short = base_m2_inv.merge({"iron_pickaxe" => 1, "bucket" => 1, "flint_and_steel" => 1, "iron_ingot" => 1, "oak_planks" => 3})
    res_shield = RosegoldDragon::Brain::ProgressM2.evaluate(shield_short, "minecraft:overworld", mem)
    res_shield.recommended.should eq("gather_blocks {\"name\": \"log\", \"count\": 4}")

    no_fuel_smelt = base_m2_inv.merge({"raw_iron" => 7})
    res_no_fuel = RosegoldDragon::Brain::ProgressM2.evaluate(no_fuel_smelt, "minecraft:overworld", mem)
    res_no_fuel.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    res_no_fuel.recommended.should eq("gather_blocks {\"name\": \"log\", \"count\": 4}")

    with_log_fuel = no_fuel_smelt.merge({"oak_log" => 1})
    res_log_fuel = RosegoldDragon::Brain::ProgressM2.evaluate(with_log_fuel, "minecraft:overworld", mem)
    res_log_fuel.recommended.should contain("smelt_item")

    with_plank_fuel = no_fuel_smelt.merge({"spruce_planks" => 2})
    res_plank_fuel = RosegoldDragon::Brain::ProgressM2.evaluate(with_plank_fuel, "minecraft:overworld", mem)
    res_plank_fuel.recommended.should contain("smelt_item")
  end

  it "does not regress to S0 for missing stations once S0 is passed in a life" do
    mem = RosegoldDragon::Brain::Memory.new
    passed_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(passed_s0: true)

    no_stations_with_mats = {
      "stone_pickaxe" => 1,
      "stone_sword"   => 1,
      "oak_log"       => 1,
      "cobblestone"   => 8,
      "raw_iron"      => 7,
      "coal"          => 2,
    }
    res_s1 = RosegoldDragon::Brain::ProgressM2.evaluate(no_stations_with_mats, "minecraft:overworld", mem, passed_flags)
    res_s1.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    res_s1.recommended.should contain("smelt_item")

    no_furnace_low_cobble = {
      "stone_pickaxe" => 1,
      "stone_sword"   => 1,
      "raw_iron"      => 7,
      "coal"          => 2,
      "cobblestone"   => 3,
    }
    res_sub = RosegoldDragon::Brain::ProgressM2.evaluate(no_furnace_low_cobble, "minecraft:overworld", mem, passed_flags)
    res_sub.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    res_sub.recommended.should contain("gather_blocks")
    res_sub.recommended.should contain("cobblestone")

    no_table_s2 = {
      "stone_pickaxe" => 1,
      "stone_sword"   => 1,
      "iron_ingot"    => 7,
      "stick"         => 2,
    }
    res_s2 = RosegoldDragon::Brain::ProgressM2.evaluate(no_table_s2, "minecraft:overworld", mem, passed_flags)
    res_s2.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S2Kit)
    res_s2.recommended.should eq("gather_blocks {\"name\": \"log\", \"count\": 4}")

    lost_sword = {"stone_pickaxe" => 1, "crafting_table" => 1, "furnace" => 1}
    res_lost = RosegoldDragon::Brain::ProgressM2.evaluate(lost_sword, "minecraft:overworld", mem, passed_flags)
    res_lost.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S0BaseKit)
  end

  it "skips and clears death recovery on drowning or hazardous death waypoints" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60)
    dry = RosegoldDragon::Nav::BlockPos.new(0, 61, 0)
    RosegoldDragon::Brain::ProgressM2.death_waypoint_hazardous?(world, dry).should be_false

    world.set(1, 61, 0, "water")
    RosegoldDragon::Brain::ProgressM2.death_waypoint_hazardous?(world, RosegoldDragon::Nav::BlockPos.new(1, 61, 0)).should be_true

    world.set(2, 62, 0, "water")
    RosegoldDragon::Brain::ProgressM2.death_waypoint_hazardous?(world, RosegoldDragon::Nav::BlockPos.new(2, 61, 0)).should be_true

    world.set(3, 61, 0, "lava")
    RosegoldDragon::Brain::ProgressM2.death_waypoint_hazardous?(world, RosegoldDragon::Nav::BlockPos.new(3, 61, 0)).should be_true

    mem1 = RosegoldDragon::Brain::Memory.new
    mem1.set("death", "overworld", 10, 60, 10)
    drown_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      death_distance: 20.0,
      death_age_seconds: 30,
      death_cause_drowning: true,
    )
    res_drown = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem1, drown_flags)
    res_drown.recommended.should_not contain("move_to")
    mem1.has?("death").should be_false

    mem2 = RosegoldDragon::Brain::Memory.new
    mem2.set("death", "overworld", 10, 60, 10)
    haz_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      death_distance: 20.0,
      death_age_seconds: 30,
      death_waypoint_hazardous: true,
    )
    res_haz = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem2, haz_flags)
    res_haz.recommended.should_not contain("move_to")
    mem2.has?("death").should be_false
  end

  it "prefers underground cobblestone or iron work at night in shelter when holding a pickaxe" do
    mem = RosegoldDragon::Brain::Memory.new
    shelter_night = RosegoldDragon::Brain::ProgressM2::Flags.new(time_of_day: 14_000_i64, in_shelter: true)

    s2_low_cobble = base_m2_inv.merge({"iron_pickaxe" => 1, "bucket" => 1, "flint_and_steel" => 1, "cobblestone" => 10})
    res_cobble = RosegoldDragon::Brain::ProgressM2.evaluate(s2_low_cobble, "minecraft:overworld", mem, shelter_night)
    res_cobble.recommended.should eq("gather_blocks {\"name\": \"cobblestone\", \"count\": 26}")

    s1_night_shelter = base_m2_inv.merge({"iron_pickaxe" => 1, "bucket" => 1, "cobblestone" => 10})
    res_iron = RosegoldDragon::Brain::ProgressM2.evaluate(s1_night_shelter, "minecraft:overworld", mem, shelter_night)
    res_iron.recommended.should eq("mine_ore {\"ore\": \"iron\", \"count\": 1}")

    wood_pick_shelter = {"wooden_pickaxe" => 1}
    res_wood_pick = RosegoldDragon::Brain::ProgressM2.evaluate(wood_pick_shelter, "minecraft:overworld", mem, shelter_night)
    res_wood_pick.recommended.should contain("gather_blocks")
    res_wood_pick.recommended.should contain("cobblestone")

    empty_shelter = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, shelter_night)
    empty_shelter.recommended.should contain("wait_or_unstuck")
  end

  it "recommends mining coal for fuel when underground or at night with no wood" do
    mem = RosegoldDragon::Brain::Memory.new
    # Forest-plains-01 trace: underground at y=51 in shelter needing fuel for smelting.
    inv = base_m2_inv.merge({
      "cobblestone" => 92,
      "raw_iron"    => 3,
      "iron_ingot"  => 4,
      "stick"       => 1,
    })

    underground_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      time_of_day: 2_000_i64,
      in_shelter: true,
      bot_y: 51,
    )
    res_ug = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, underground_flags)
    res_ug.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    res_ug.recommended.should eq("mine_ore {\"ore\": \"coal\", \"count\": 2}")

    night_surface_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      time_of_day: 15_000_i64,
      in_shelter: true,
      bot_y: 64,
    )
    res_night = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, night_surface_flags)
    res_night.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S1Iron)
    res_night.recommended.should eq("mine_ore {\"ore\": \"coal\", \"count\": 2}")

    day_surface_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      time_of_day: 2_000_i64,
      in_shelter: false,
      bot_y: 64,
    )
    res_day = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, day_surface_flags)
    res_day.recommended.should eq("gather_blocks {\"name\": \"log\", \"count\": 4}")
  end

  it "switches immediately to fallback after two gather_blocks out_of_reach failures" do
    mem = RosegoldDragon::Brain::Memory.new
    inv = base_m2_inv.merge({"raw_iron" => 7})

    one_fail = RosegoldDragon::Brain::ProgressM2::Flags.new(
      explore_direction: "west",
      consecutive_gather_out_of_reach: 1,
      consecutive_same_rec: 1,
    )
    res_one = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, one_fail)
    res_one.recommended.should eq("gather_blocks {\"name\": \"log\", \"count\": 4}")

    two_fails = RosegoldDragon::Brain::ProgressM2::Flags.new(
      explore_direction: "west",
      consecutive_gather_out_of_reach: 2,
      consecutive_same_rec: 2,
    )
    res_two = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem, two_fails)
    res_two.recommended.should eq("explore {\"distance\": 32, \"direction\": \"west\"}")
  end

  it "collects a water_bucket before going to lava in S3 when water is nearby" do
    inv = base_m2_inv.merge({
      "iron_pickaxe"    => 1,
      "bucket"          => 1,
      "flint_and_steel" => 1,
      "cobblestone"     => 40,
    })

    # With lava_pool in memory and nearby_water=true, recommends collect_fluid water first.
    mem_lava = RosegoldDragon::Brain::Memory.new
    mem_lava.set("lava_pool", "overworld", 40, -50, -18)
    flags_water = RosegoldDragon::Brain::ProgressM2::Flags.new(
      nearby_water: true,
      explore_direction: "east",
    )
    res_mem = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem_lava, flags_water)
    res_mem.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
    res_mem.recommended.should eq("collect_fluid {\"fluid\": \"water\"}")
    res_mem.fallback.should eq("explore {\"distance\": 64, \"direction\": \"east\"}")

    # With nearby_lava=true and nearby_water=true, still recommends collect_fluid water first.
    mem_empty = RosegoldDragon::Brain::Memory.new
    flags_both = RosegoldDragon::Brain::ProgressM2::Flags.new(
      nearby_lava: true,
      nearby_water: true,
      explore_direction: "north",
    )
    res_both = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem_empty, flags_both)
    res_both.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
    res_both.recommended.should eq("collect_fluid {\"fluid\": \"water\"}")

    # Once carrying a water_bucket, proceeds to build_portal.
    inv_with_water = inv.reject { |k, _| k == "bucket" }.merge({"water_bucket" => 1})
    res_ready_mem = RosegoldDragon::Brain::ProgressM2.evaluate(inv_with_water, "minecraft:overworld", mem_lava, flags_water)
    res_ready_mem.stage.should eq(RosegoldDragon::Brain::ProgressM2::Stage::S3Portal)
    res_ready_mem.recommended.should eq("build_portal {\"method\": \"auto\"}")

    res_ready_lava = RosegoldDragon::Brain::ProgressM2.evaluate(inv_with_water, "minecraft:overworld", mem_empty, flags_both)
    res_ready_lava.recommended.should eq("build_portal {\"method\": \"auto\"}")

    # Stagnation on collect_fluid switches to explore in the next cardinal direction.
    flags_stag = RosegoldDragon::Brain::ProgressM2::Flags.new(
      nearby_water: true,
      nearby_lava: true,
      explore_direction: "east",
      consecutive_same_rec: 3,
    )
    res_stag = RosegoldDragon::Brain::ProgressM2.evaluate(inv, "minecraft:overworld", mem_lava, flags_stag)
    res_stag.recommended.should eq("explore {\"distance\": 64, \"direction\": \"south\"}")
    mem_lava.has?("lava_pool").should be_true
  end

  it "detects underground trap states in ProgressM2.trapped_underground?" do
    stage = RosegoldDragon::Brain::ProgressM2::Stage::S3Portal

    RosegoldDragon::Brain::ProgressM2.trapped_underground?(
      "overworld", -52, stage, "gather_blocks {\"name\": \"log\", \"count\": 4}"
    ).should be_true
    RosegoldDragon::Brain::ProgressM2.trapped_underground?(
      "minecraft:overworld", -52, stage, "collect_fluid {\"fluid\": \"water\"}"
    ).should be_true
    RosegoldDragon::Brain::ProgressM2.trapped_underground?(
      "overworld", -52, stage, "wait_or_unstuck {\"ticks\": 200}"
    ).should be_true

    RosegoldDragon::Brain::ProgressM2.trapped_underground?(
      "overworld", 64, stage, "gather_blocks {\"name\": \"log\", \"count\": 4}"
    ).should be_false
    RosegoldDragon::Brain::ProgressM2.trapped_underground?(
      "the_nether", -52, stage, "gather_blocks {\"name\": \"log\", \"count\": 4}"
    ).should be_false
    RosegoldDragon::Brain::ProgressM2.trapped_underground?(
      "overworld", -52, stage, "mine_ore {\"ore\": \"iron\", \"count\": 3}"
    ).should be_false
  end

  it "overrides underground gather_blocks log, collect_fluid water, and wait_or_unstuck to explore" do
    mem = RosegoldDragon::Brain::Memory.new

    # Underground at y=-52 needing logs in S2 -> explore to ascend instead of failing with no_candidates.
    no_wood_s2 = base_m2_inv.merge({"iron_ingot" => 7})
    ug_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      bot_y: -52,
      explore_direction: "north",
    )
    res_log = RosegoldDragon::Brain::ProgressM2.evaluate(no_wood_s2, "minecraft:overworld", mem, ug_flags)
    res_log.recommended.should eq("explore {\"distance\": 32, \"direction\": \"north\"}")
    res_log.fallback.should eq("explore {\"distance\": 32, \"direction\": \"east\"}")

    # Underground at y=-52 stuck in night shelter wait_or_unstuck -> explore to ascend.
    ug_wait_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      bot_y: -52,
      time_of_day: 14_000_i64,
      in_shelter: true,
      explore_direction: "west",
    )
    res_wait = RosegoldDragon::Brain::ProgressM2.evaluate({} of String => Int32, "minecraft:overworld", mem, ug_wait_flags)
    res_wait.recommended.should eq("explore {\"distance\": 32, \"direction\": \"west\"}")
    res_wait.fallback.should eq("explore {\"distance\": 32, \"direction\": \"north\"}")

    # Urgent eat_food survival override is NOT overridden even underground.
    eat_ug_flags = RosegoldDragon::Brain::ProgressM2::Flags.new(
      bot_y: -52,
      health: 6.0,
      food_bar: 10,
      explore_direction: "east",
    )
    res_eat = RosegoldDragon::Brain::ProgressM2.evaluate(base_m2_inv, "minecraft:overworld", mem, eat_ug_flags)
    res_eat.recommended.should eq("eat_food {}")
  end

  it "avoids coastal night lava_search when water bucket is needed or lava_search was blocked" do
    mem = RosegoldDragon::Brain::Memory.new
    portal_inv = base_m2_inv.merge({
      "iron_pickaxe"    => 1,
      "bucket"          => 1,
      "flint_and_steel" => 1,
      "cobblestone"     => 40,
    })

    coastal_night = RosegoldDragon::Brain::ProgressM2::Flags.new(
      time_of_day: 15_000_i64,
      nearby_water: true,
      bot_y: 63,
      explore_direction: "south",
    )
    res_water = RosegoldDragon::Brain::ProgressM2.evaluate(portal_inv, "minecraft:overworld", mem, coastal_night)
    res_water.recommended.should eq("collect_fluid {\"fluid\": \"water\"}")

    blocked_night = RosegoldDragon::Brain::ProgressM2::Flags.new(
      time_of_day: 15_000_i64,
      last_lava_search_blocked: true,
      explore_direction: "south",
    )
    res_blocked = RosegoldDragon::Brain::ProgressM2.evaluate(portal_inv, "minecraft:overworld", mem, blocked_night)
    res_blocked.recommended.should_not contain("lava_search")
    res_blocked.recommended.should contain("explore")

    blocked_step_rec, _ = RosegoldDragon::Brain::ProgressM2.s3_lava_search_step(2, "east", false, false, true)
    blocked_step_rec.should eq("explore {\"distance\": 64, \"direction\": \"east\"}")
  end
end
