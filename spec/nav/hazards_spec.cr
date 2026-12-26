require "../spec_helper"

describe RosegoldDragon::Nav::Hazards do
  it "classifies all required hazardous blocks and ignores safe blocks" do
    hazardous = [
      "lava", "flowing_lava", "fire", "soul_fire", "magma_block",
      "cactus", "sweet_berry_bush", "campfire", "soul_campfire",
      "wither_rose", "powder_snow",
    ]

    hazardous.each do |name|
      RosegoldDragon::Nav::Hazards.hazard?(name).should be_true
      RosegoldDragon::Nav::Hazards.hazard?("minecraft:#{name}").should be_true
    end

    ["air", "stone", "water", "oak_log", "dirt", nil].each do |safe|
      RosegoldDragon::Nav::Hazards.hazard?(safe).should be_false
    end
  end

  it "distinguishes lethal blocks from non-lethal hazards" do
    ["lava", "flowing_lava", "fire", "soul_fire"].each do |name|
      RosegoldDragon::Nav::Hazards.lethal?(name).should be_true
    end

    ["cactus", "magma_block", "sweet_berry_bush", "stone", nil].each do |name|
      RosegoldDragon::Nav::Hazards.lethal?(name).should be_false
    end
  end

  it "applies adjacent hazard penalty near lava or cactus and zero on safe ground" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    RosegoldDragon::Nav::Hazards.adjacent_penalty(world, 0, 64, 0).should eq(0.0)

    world.set(1, 64, 0, "cactus")
    cactus_pen = RosegoldDragon::Nav::Hazards.adjacent_penalty(world, 0, 64, 0)
    cactus_pen.should be > 0.0

    world.set(-1, 64, 0, "lava")
    lava_pen = RosegoldDragon::Nav::Hazards.adjacent_penalty(world, 0, 64, 0)
    lava_pen.should be > cactus_pen
  end

  it "evaluates safe_fall? for solid landings and water landings" do
    RosegoldDragon::Nav::Hazards.safe_fall?(0, false).should be_true
    RosegoldDragon::Nav::Hazards.safe_fall?(3, false).should be_true
    RosegoldDragon::Nav::Hazards.safe_fall?(4, false).should be_false
    RosegoldDragon::Nav::Hazards.safe_fall?(15, false).should be_false
    RosegoldDragon::Nav::Hazards.safe_fall?(15, true).should be_true
  end

  it "detects void relative to world min_y" do
    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63, min_y: -64, max_y: 319)
    RosegoldDragon::Nav::Hazards.void?(world, -64).should be_true
    RosegoldDragon::Nav::Hazards.void?(world, -65).should be_true
    RosegoldDragon::Nav::Hazards.void?(world, -63).should be_false
  end

  it "distinguishes breakable blocks, dig costs, and anti-lava peek safety" do
    RosegoldDragon::Nav::Hazards.breakable?("dirt").should be_true
    RosegoldDragon::Nav::Hazards.breakable?("stone").should be_true
    RosegoldDragon::Nav::Hazards.breakable?("bedrock").should be_false
    RosegoldDragon::Nav::Hazards.breakable?("lava").should be_false
    RosegoldDragon::Nav::Hazards.breakable?("obsidian").should be_false

    RosegoldDragon::Nav::Hazards.dig_cost("dirt").should be < RosegoldDragon::Nav::Hazards.dig_cost("stone")
    RosegoldDragon::Nav::Hazards.dig_cost("stone").should be < RosegoldDragon::Nav::Hazards.dig_cost("deepslate")

    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
    world.set(2, 64, 0, "stone")
    RosegoldDragon::Nav::Hazards.safe_to_dig?(world, RosegoldDragon::Nav::BlockPos.new(2, 64, 0)).should be_true

    world.set(3, 64, 0, "lava")
    RosegoldDragon::Nav::Hazards.safe_to_dig?(world, RosegoldDragon::Nav::BlockPos.new(2, 64, 0)).should be_false
  end

  it "applies Nether hazard profile multipliers and treats nether_portal as passable" do
    profile = RosegoldDragon::Nav::Hazards.profile("minecraft:the_nether")
    profile.slow_cost_multiplier.should eq(2.0)
    profile.drop_edge_cost_multiplier.should eq(3.0)
    profile.portal_passable.should be_true
    RosegoldDragon::Nav::WorldView.non_solid_block?("nether_portal").should be_true

    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60, min_y: 0, max_y: 127, ground_block: "netherrack")
    RosegoldDragon::Nav::Hazards.step_cost_multiplier(world, RosegoldDragon::Nav::BlockPos.new(0, 61, 0), profile).should eq(1.0)

    world.set(0, 60, 0, "soul_sand")
    RosegoldDragon::Nav::Hazards.step_cost_multiplier(world, RosegoldDragon::Nav::BlockPos.new(0, 61, 0), profile).should eq(2.0)

    world.set(0, 60, 0, "soul_soil")
    RosegoldDragon::Nav::Hazards.step_cost_multiplier(world, RosegoldDragon::Nav::BlockPos.new(0, 61, 0), profile).should eq(2.0)

    # Carve a 5-block drop directly east of (5, 61, 0).
    world.fill(6, 56, 0, 6, 61, 0, "air")
    RosegoldDragon::Nav::Hazards.near_deep_drop?(world, RosegoldDragon::Nav::BlockPos.new(5, 61, 0), 3).should be_true
    RosegoldDragon::Nav::Hazards.step_cost_multiplier(world, RosegoldDragon::Nav::BlockPos.new(5, 61, 0), profile).should eq(3.0)
  end

  it "computes water depth and applies overworld deep-water cost penalties" do
    overworld = RosegoldDragon::Nav::Hazards.profile("minecraft:overworld")
    overworld.deep_water_cost_multiplier.should eq(6.0)

    world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 60)
    RosegoldDragon::Nav::Hazards.water_depth(world, RosegoldDragon::Nav::BlockPos.new(0, 61, 0)).should eq(0)

    # 1-block shallow puddle stays multiplier 1.0.
    world.set(1, 61, 0, "water")
    RosegoldDragon::Nav::Hazards.water_depth(world, RosegoldDragon::Nav::BlockPos.new(1, 61, 0)).should eq(1)
    RosegoldDragon::Nav::Hazards.step_cost_multiplier(world, RosegoldDragon::Nav::BlockPos.new(1, 61, 0), overworld).should eq(1.0)

    # 2-block deep water applies 6x when head is dry and 12x when head is submerged.
    world.set(2, 61, 0, "water")
    world.set(2, 62, 0, "water")
    RosegoldDragon::Nav::Hazards.water_depth(world, RosegoldDragon::Nav::BlockPos.new(2, 62, 0)).should eq(2)
    RosegoldDragon::Nav::Hazards.step_cost_multiplier(world, RosegoldDragon::Nav::BlockPos.new(2, 62, 0), overworld).should eq(6.0)
    RosegoldDragon::Nav::Hazards.step_cost_multiplier(world, RosegoldDragon::Nav::BlockPos.new(2, 61, 0), overworld).should eq(12.0)
  end

  it "rejects digging adjacent to water on all six faces in safe_to_dig?" do
    target = RosegoldDragon::Nav::BlockPos.new(0, 65, 0)
    RosegoldDragon::Nav::Hazards::SIX_FACE_OFFSETS.each do |dx, dy, dz|
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      world.set(target, "stone")
      world.set(target.plus(dx, dy, dz), "water")
      RosegoldDragon::Nav::Hazards.safe_to_dig?(world, target).should be_false
    end
  end
end
