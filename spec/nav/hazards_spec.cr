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
end
