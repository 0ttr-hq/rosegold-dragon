require "../spec_helper"

describe RosegoldDragon::Skills::Build do
  describe ".enclosed_shelter?" do
    it "returns true for a compact 1x1x2 enclosed hut with walls and roof" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      feet = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)

      # 4 cardinal 2-high walls
      [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].each do |dx, dz|
        world.set(dx, 64, dz, "cobblestone")
        world.set(dx, 65, dz, "cobblestone")
      end
      # Roof at y+2
      world.set(0, 66, 0, "cobblestone")

      RosegoldDragon::Skills::Build.enclosed_shelter?(world, feet).should be_true
    end

    it "returns true for a 3x3 enclosed room with roof at y+3" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      feet = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)

      # Walls at distance 2
      [{2, 0}, {-2, 0}, {0, 2}, {0, -2}].each do |dx, dz|
        world.set(dx, 64, dz, "oak_planks")
        world.set(dx, 65, dz, "oak_planks")
      end
      world.set(0, 67, 0, "oak_planks")

      RosegoldDragon::Skills::Build.enclosed_shelter?(world, feet).should be_true
    end

    it "returns true for a dug-down 3-block hole capped overhead" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      world.set(0, 63, 0, "dirt") # roof cap
      world.set(0, 62, 0, "air")  # head
      world.set(0, 61, 0, "air")  # feet
      # surrounding blocks at y=61, 62 and floor at y=60 are default stone
      feet = RosegoldDragon::Nav::BlockPos.new(0, 61, 0)

      RosegoldDragon::Skills::Build.enclosed_shelter?(world, feet).should be_true
    end

    it "returns false when roof is missing" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      feet = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
      [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].each do |dx, dz|
        world.set(dx, 64, dz, "cobblestone")
        world.set(dx, 65, dz, "cobblestone")
      end

      RosegoldDragon::Skills::Build.enclosed_shelter?(world, feet).should be_false
    end

    it "returns false when any wall has an open doorway or 1-block mob gap" do
      world = RosegoldDragon::Nav::InMemoryWorldView.new(ground_y: 63)
      feet = RosegoldDragon::Nav::BlockPos.new(0, 64, 0)
      [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].each do |dx, dz|
        world.set(dx, 64, dz, "cobblestone")
        world.set(dx, 65, dz, "cobblestone")
      end
      world.set(0, 66, 0, "cobblestone")

      # Knock out upper block on east wall
      world.set(1, 65, 0, "air")
      RosegoldDragon::Skills::Build.enclosed_shelter?(world, feet).should be_false

      # Restore east wall, knock out floor
      world.set(1, 65, 0, "cobblestone")
      world.set(0, 63, 0, "air")
      RosegoldDragon::Skills::Build.enclosed_shelter?(world, feet).should be_false
    end
  end
end
