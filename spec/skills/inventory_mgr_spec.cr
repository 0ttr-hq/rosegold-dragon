require "../spec_helper"

describe RosegoldDragon::Skills::InventoryMgr do
  it "counts total food across all recognized food items" do
    inv = {
      "cooked_beef" => 3,
      "apple"       => 2,
      "beef"        => 4,
      "cobblestone" => 32,
      "stone_sword" => 1,
      "bread"       => 1,
    }
    RosegoldDragon::Skills::InventoryMgr.total_food_count(inv).should eq(10)
  end

  it "selects the highest-priority food in inventory" do
    inv = {"apple" => 4, "beef" => 3, "cooked_porkchop" => 2}
    RosegoldDragon::Skills::InventoryMgr.best_food(inv).should eq("cooked_porkchop")

    raw_only = {"beef" => 2, "salmon" => 1}
    RosegoldDragon::Skills::InventoryMgr.best_food(raw_only).should eq("beef")

    empty = {"stone" => 10}
    RosegoldDragon::Skills::InventoryMgr.best_food(empty).should be_nil
  end

  it "selects the best tool for stone, wood, and dirt blocks" do
    inv = {
      "wooden_pickaxe" => 1,
      "stone_pickaxe"  => 1,
      "iron_axe"       => 1,
      "wooden_shovel"  => 1,
    }

    RosegoldDragon::Skills::InventoryMgr.best_tool_for("stone", inv).should eq("stone_pickaxe")
    RosegoldDragon::Skills::InventoryMgr.best_tool_for("coal_ore", inv).should eq("stone_pickaxe")
    RosegoldDragon::Skills::InventoryMgr.best_tool_for("oak_log", inv).should eq("iron_axe")
    RosegoldDragon::Skills::InventoryMgr.best_tool_for("dirt", inv).should eq("wooden_shovel")
    RosegoldDragon::Skills::InventoryMgr.best_tool_for("glass", inv).should be_nil
  end

  it "selects the strongest weapon in inventory" do
    inv = {"wooden_sword" => 1, "stone_sword" => 1, "wooden_axe" => 1}
    RosegoldDragon::Skills::InventoryMgr.best_weapon(inv).should eq("stone_sword")

    inv_iron = inv.merge({"iron_sword" => 1})
    RosegoldDragon::Skills::InventoryMgr.best_weapon(inv_iron).should eq("iron_sword")

    RosegoldDragon::Skills::InventoryMgr.best_weapon({"dirt" => 5}).should be_nil
  end

  it "maps logs to planks and picks scaffold blocks" do
    RosegoldDragon::Skills::InventoryMgr.log_to_planks("spruce_log").should eq("spruce_planks")
    RosegoldDragon::Skills::InventoryMgr.log_to_planks("dark_oak_log").should eq("dark_oak_planks")

    inv = {"dirt" => 12, "cobblestone" => 8, "oak_planks" => 4}
    RosegoldDragon::Skills::InventoryMgr.best_scaffold(inv).should eq("cobblestone")
    RosegoldDragon::Skills::InventoryMgr.total_scaffold_count(inv).should eq(24)
  end
end
