require "../spec_helper"

describe "M2 Snapshot phase view and bounding" do
  it "keeps M0 and M1 JSON free of M2-only keys" do
    snap = RosegoldDragon::Brain::StateSnapshot.new(
      tick: 10_i64,
      goal: "M0 goal",
      dimension: "minecraft:overworld",
      time_of_day: 100_i64,
      pos: RosegoldDragon::Brain::Vec3Data.new(1.0, 64.0, 2.0),
      health: 20.0,
      food: 20,
      saturation: 5.0,
      stuck: false,
      last_action: nil,
      inventory: {"oak_log" => 4},
      nearby_blocks: [] of RosegoldDragon::Brain::NearbyBlock,
      nearby_entities: [] of RosegoldDragon::Brain::NearbyEntity,
      recent_outcomes: [] of RosegoldDragon::Brain::ActionOutcome,
    )
    json = JSON.parse(snap.to_json).as_h
    ["phase", "progress", "memory", "threats", "others", "other_stacks"].each do |key|
      json.has_key?(key).should be_false
    end
  end

  it "returns 0 time_of_day outside the overworld" do
    RosegoldDragon::Brain::SnapshotBuilder.compute_time_of_day("minecraft:overworld", 2000_i64, 500_i64).should eq(2000_i64)
    RosegoldDragon::Brain::SnapshotBuilder.compute_time_of_day("minecraft:the_nether", 6000_i64, 500_i64).should eq(0_i64)
    RosegoldDragon::Brain::SnapshotBuilder.compute_time_of_day("minecraft:the_end", 6000_i64, 500_i64).should eq(0_i64)
  end

  it "splits threats and others and filters inventory by phase" do
    ents = [
      RosegoldDragon::Brain::NearbyEntity.new(1_i64, "blaze", 1.0, 64.0, 1.0, 5.0),
      RosegoldDragon::Brain::NearbyEntity.new(2_i64, "ghast", 10.0, 72.0, 10.0, 15.0),
      RosegoldDragon::Brain::NearbyEntity.new(3_i64, "item", 2.0, 64.0, 2.0, 3.0),
      RosegoldDragon::Brain::NearbyEntity.new(4_i64, "item", 3.0, 64.0, 3.0, 4.0),
      RosegoldDragon::Brain::NearbyEntity.new(5_i64, "strider", 4.0, 64.0, 4.0, 6.0),
    ]
    threats, others = RosegoldDragon::Brain::SnapshotBuilder.split_entities(ents)
    threats.size.should eq(2)
    others["item"].should eq(2)
    others["strider"].should eq(1)

    inv = {"blaze_rod" => 4, "iron_pickaxe" => 1, "dirt" => 65, "granite" => 20}
    kept, other_stacks = RosegoldDragon::Brain::SnapshotBuilder.filter_inventory_for_phase(inv, "m2.s6_rods")
    kept.has_key?("blaze_rod").should be_true
    kept.has_key?("dirt").should be_false
    other_stacks.should eq(3) # dirt: 2 stacks, granite: 1 stack
  end

  it "bounds worst-case snapshots for every M2 stage within 2000 tokens while preserving phase, progress, and memory" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("home_portal", "overworld", 123, 64, -456)
    mem.set("nether_portal", "the_nether", 15, 62, -57)
    mem.set("fortress", "the_nether", 210, 66, -180)
    mem.set("spawner", "the_nether", 218, 68, -172)
    mem.set("lava_pool", "overworld", 110, 61, -440)
    mem.set("death", "the_nether", 190, 58, -120)

    stages = [
      RosegoldDragon::Brain::ProgressM2::Stage::S0BaseKit,
      RosegoldDragon::Brain::ProgressM2::Stage::S1Iron,
      RosegoldDragon::Brain::ProgressM2::Stage::S2Kit,
      RosegoldDragon::Brain::ProgressM2::Stage::S3Portal,
      RosegoldDragon::Brain::ProgressM2::Stage::S4Enter,
      RosegoldDragon::Brain::ProgressM2::Stage::S5Fortress,
      RosegoldDragon::Brain::ProgressM2::Stage::S6Rods,
      RosegoldDragon::Brain::ProgressM2::Stage::S7Pearls,
    ]

    stages.each do |stage|
      keys = RosegoldDragon::Brain::SnapshotBuilder.key_blocks_for_phase(stage.id)
      keys.size.should be <= 10

      eval_res = RosegoldDragon::Brain::ProgressM2.evaluate(
        {"iron_ingot" => 7, "cobblestone" => 64, "blaze_rod" => 3},
        stage.id.includes?("s5") || stage.id.includes?("s6") || stage.id.includes?("s7") ? "minecraft:the_nether" : "minecraft:overworld",
        mem,
        RosegoldDragon::Brain::ProgressM2::Flags.new(
          explore_direction: "south",
          time_of_day: 6000_i64,
          death_distance: 40.0,
          death_age_seconds: 60,
        ),
      )

      blocks = Array.new(24) do |i|
        RosegoldDragon::Brain::NearbyBlock.new(keys[i % keys.size], 100 + i, 64, -200 - i, (i + 1).to_f64)
      end
      threats = Array.new(8) do |i|
        RosegoldDragon::Brain::NearbyEntity.new((1000 + i).to_i64, "wither_skeleton", 100.5 + i, 64.0, -200.5 - i, (i + 2).to_f64)
      end
      others = {"item" => 12, "strider" => 4, "experience_orb" => 9, "zombified_piglin_extra" => 3}
      outcomes = Array.new(5) do |i|
        RosegoldDragon::Brain::ActionOutcome.new(i + 1, "nether_travel", false, "x" * 120)
      end
      inv = {} of String => Int32
      20.times { |i| inv["priority_item_#{i}"] = i + 1 }

      snap = RosegoldDragon::Brain::StateSnapshot.new(
        tick: 99999_i64,
        goal: eval_res.goal_text,
        dimension: "minecraft:the_nether",
        time_of_day: 0_i64,
        pos: RosegoldDragon::Brain::Vec3Data.new(210.25, 66.0, -180.75),
        health: 18.5,
        food: 16,
        saturation: 4.5,
        stuck: false,
        last_action: "nether_travel: " + ("a" * 160),
        inventory: inv,
        nearby_blocks: blocks,
        nearby_entities: [] of RosegoldDragon::Brain::NearbyEntity,
        recent_outcomes: outcomes,
        phase: stage.id,
        progress: eval_res.progress,
        memory: mem,
        threats: threats,
        others: others,
        other_stacks: 7,
      )

      bounded = snap.bounded(2000)
      bounded.estimated_tokens.should be <= 2000
      bounded.phase.should eq(stage.id)
      bounded.progress.should eq(eval_res.progress)
      bounded.memory.not_nil!.size.should eq(6)
      bounded.health.should eq(18.5)
      bounded.goal.should eq(eval_res.goal_text)
    end
  end
end
