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
end
