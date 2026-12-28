require "../spec_helper"

describe RosegoldDragon::Brain::Memory do
  it "stores, updates, normalizes dimensions, and round-trips JSON" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("home_portal", "minecraft:overworld", 12, 64, -5)
    mem.size.should eq(1)
    mem.get("home_portal").not_nil!.dimension.should eq("overworld")

    # Updating an existing key keeps size unchanged
    mem.set("home_portal", "overworld", 14, 65, -4)
    mem.size.should eq(1)
    mem.get("home_portal").not_nil!.x.should eq(14)

    decoded = RosegoldDragon::Brain::Memory.from_json(mem.to_json)
    decoded.size.should eq(1)
    wp = decoded.get("home_portal").not_nil!
    wp.dimension.should eq("overworld")
    wp.x.should eq(14)
    wp.y.should eq(65)
    wp.z.should eq(-4)
  end

  it "caps waypoints at 6 and evicts non-pinned entries first" do
    mem = RosegoldDragon::Brain::Memory.new
    mem.set("home_portal", "overworld", 0, 64, 0)
    mem.set("nether_portal", "the_nether", 1, 64, 1)
    mem.set("fortress", "the_nether", 100, 64, 200)
    mem.set("spawner", "the_nether", 105, 65, 205)
    mem.set("lava_pool", "overworld", -10, 60, -10)
    mem.set("death", "the_nether", 50, 50, 50)
    mem.size.should eq(6)

    mem.set("bastion", "the_nether", -80, 60, 80)
    mem.size.should eq(6)
    mem.has?("lava_pool").should be_false
    mem.has?("home_portal").should be_true
    mem.has?("nether_portal").should be_true
    mem.has?("fortress").should be_true
    mem.has?("spawner").should be_true
    mem.has?("bastion").should be_true
  end
end
