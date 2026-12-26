require "../spec_helper"

describe RosegoldDragon::Brain::ExploreSpiral do
  it "follows leg lengths 1, 1, 2, 2, 3, 3 rotating east, south, west, north" do
    steps = (0..11).map { |i| RosegoldDragon::Brain::ExploreSpiral.step_at(i) }
    steps.map(&.direction).should eq([
      "east",
      "south",
      "west", "west",
      "north", "north",
      "east", "east", "east",
      "south", "south", "south",
    ])
    steps.map(&.leg_length).should eq([1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3])
  end

  it "visits 36 distinct cells without revisiting any cell or returning to origin" do
    visited = Set({Int32, Int32}).new
    visited.add({0, 0})

    (0...36).each do |i|
      x, z, _dir = RosegoldDragon::Brain::ExploreSpiral.target_at(0, 0, i, 32)
      visited.includes?({x, z}).should be_false
      visited.add({x, z})
    end

    visited.size.should eq(37)
  end

  it "jumps to the first step of the next leg on blocked moves" do
    RosegoldDragon::Brain::ExploreSpiral.next_leg_start(0).should eq(1)
    RosegoldDragon::Brain::ExploreSpiral.next_leg_start(1).should eq(2)
    RosegoldDragon::Brain::ExploreSpiral.next_leg_start(2).should eq(4)
    RosegoldDragon::Brain::ExploreSpiral.next_leg_start(3).should eq(4)
    RosegoldDragon::Brain::ExploreSpiral.next_leg_start(4).should eq(6)
    RosegoldDragon::Brain::ExploreSpiral.next_leg_start(5).should eq(6)
    RosegoldDragon::Brain::ExploreSpiral.next_leg_start(6).should eq(9)
  end

  it "computes Euclidean distance from origin" do
    RosegoldDragon::Brain::ExploreSpiral.distance_from_origin(3.0, 4.0, 0.0, 0.0).should eq(5.0)
    RosegoldDragon::Brain::ExploreSpiral.distance_from_origin(10.0, 10.0, 10.0, 10.0).should eq(0.0)
  end
end
