module RosegoldDragon
  module Skills
    module InventoryMgr
      # Ordered from best to worst saturation/nutrition for selection priority.
      FOOD_ITEMS = [
        "golden_apple",
        "cooked_beef",
        "cooked_porkchop",
        "cooked_mutton",
        "cooked_salmon",
        "cooked_chicken",
        "cooked_cod",
        "cooked_rabbit",
        "bread",
        "baked_potato",
        "pumpkin_pie",
        "rabbit_stew",
        "mushroom_stew",
        "beetroot_soup",
        "carrot",
        "apple",
        "melon_slice",
        "sweet_berries",
        "dried_kelp",
        "beetroot",
        "beef",
        "porkchop",
        "mutton",
        "chicken",
        "rabbit",
        "cod",
        "salmon",
      ]

      FOOD_ITEM_SET = FOOD_ITEMS.to_set

      WOOD_LOGS = [
        "oak_log",
        "spruce_log",
        "birch_log",
        "acacia_log",
        "dark_oak_log",
        "jungle_log",
        "cherry_log",
        "mangrove_log",
      ]

      WOOD_PLANKS = [
        "oak_planks",
        "spruce_planks",
        "birch_planks",
        "acacia_planks",
        "dark_oak_planks",
        "jungle_planks",
        "cherry_planks",
        "mangrove_planks",
      ]

      SCAFFOLD_BLOCKS = [
        "cobblestone",
        "dirt",
        "cobbled_deepslate",
        "stone",
        "oak_planks",
        "spruce_planks",
        "birch_planks",
        "acacia_planks",
        "dark_oak_planks",
        "jungle_planks",
        "cherry_planks",
        "mangrove_planks",
        "netherrack",
        "sand",
        "gravel",
      ]

      DISPOSABLE_SCAFFOLD_BLOCKS = [
        "dirt",
        "cobbled_deepslate",
        "netherrack",
        "sand",
        "gravel",
        "stone",
        "oak_planks",
        "spruce_planks",
        "birch_planks",
        "acacia_planks",
        "dark_oak_planks",
        "jungle_planks",
        "cherry_planks",
        "mangrove_planks",
        "cobblestone",
      ]

      PICKAXES = [
        "netherite_pickaxe",
        "diamond_pickaxe",
        "iron_pickaxe",
        "stone_pickaxe",
        "golden_pickaxe",
        "wooden_pickaxe",
      ]

      AXES = [
        "netherite_axe",
        "diamond_axe",
        "iron_axe",
        "stone_axe",
        "golden_axe",
        "wooden_axe",
      ]

      SHOVELS = [
        "netherite_shovel",
        "diamond_shovel",
        "iron_shovel",
        "stone_shovel",
        "golden_shovel",
        "wooden_shovel",
      ]

      WEAPONS = [
        "netherite_sword",
        "diamond_sword",
        "iron_sword",
        "stone_sword",
        "netherite_axe",
        "diamond_axe",
        "iron_axe",
        "stone_axe",
        "wooden_sword",
        "golden_sword",
        "wooden_axe",
        "golden_axe",
      ]

      PICKAXE_BLOCKS = Set{
        "stone",
        "cobblestone",
        "mossy_cobblestone",
        "smooth_stone",
        "stone_bricks",
        "deepslate",
        "cobbled_deepslate",
        "andesite",
        "diorite",
        "granite",
        "tuff",
        "calcite",
        "sandstone",
        "red_sandstone",
        "netherrack",
        "blackstone",
        "basalt",
        "smooth_basalt",
        "obsidian",
        "crying_obsidian",
        "furnace",
        "blast_furnace",
        "smoker",
        "iron_block",
        "coal_block",
        "terracotta",
        "bricks",
        "dripstone_block",
      }

      AXE_BLOCKS = Set{
        "crafting_table",
        "chest",
        "trapped_chest",
        "barrel",
        "bookshelf",
        "pumpkin",
        "carved_pumpkin",
        "melon",
        "ladder",
        "scaffolding",
      }

      SHOVEL_BLOCKS = Set{
        "dirt",
        "grass_block",
        "coarse_dirt",
        "rooted_dirt",
        "podzol",
        "mycelium",
        "dirt_path",
        "farmland",
        "sand",
        "red_sand",
        "gravel",
        "clay",
        "snow",
        "snow_block",
        "soul_sand",
        "soul_soil",
        "mud",
      }

      def self.total_food_count(inv : Hash(String, Int32)) : Int32
        total = 0
        inv.each do |name, count|
          next if count <= 0
          total += count if FOOD_ITEM_SET.includes?(name.lchop("minecraft:"))
        end
        total
      end

      def self.best_food(inv : Hash(String, Int32)) : String?
        FOOD_ITEMS.find { |item| inv.fetch(item, 0) > 0 }
      end

      def self.best_tool_for(block_name : String, inv : Hash(String, Int32)) : String?
        clean = block_name.lchop("minecraft:")
        candidates = if pickaxe_block?(clean)
                       PICKAXES
                     elsif axe_block?(clean)
                       AXES
                     elsif shovel_block?(clean)
                       SHOVELS
                     else
                       return nil
                     end
        candidates.find { |tool| inv.fetch(tool, 0) > 0 }
      end

      def self.best_weapon(inv : Hash(String, Int32)) : String?
        WEAPONS.find { |weapon| inv.fetch(weapon, 0) > 0 }
      end

      def self.best_scaffold(inv : Hash(String, Int32)) : String?
        SCAFFOLD_BLOCKS.find { |blk| inv.fetch(blk, 0) > 0 }
      end

      def self.best_disposable_scaffold(inv : Hash(String, Int32), reserve_cobble : Int32 = 0) : String?
        DISPOSABLE_SCAFFOLD_BLOCKS.find do |blk|
          needed = blk == "cobblestone" ? Math.max(0, reserve_cobble) : 0
          inv.fetch(blk, 0) > needed
        end
      end

      def self.total_scaffold_count(inv : Hash(String, Int32)) : Int32
        SCAFFOLD_BLOCKS.sum { |blk| Math.max(0, inv.fetch(blk, 0)) }
      end

      def self.log_to_planks(log_name : String) : String
        clean = log_name.lchop("minecraft:")
        if clean.ends_with?("_log")
          "#{clean.rchop("_log")}_planks"
        else
          "oak_planks"
        end
      end

      def self.planks_to_log(plank_name : String) : String
        clean = plank_name.lchop("minecraft:")
        if clean.ends_with?("_planks")
          "#{clean.rchop("_planks")}_log"
        else
          "oak_log"
        end
      end

      def self.any_plank_in(inv : Hash(String, Int32)) : String?
        WOOD_PLANKS.find { |p| inv.fetch(p, 0) > 0 }
      end

      def self.best_plank_in(inv : Hash(String, Int32)) : String?
        present = WOOD_PLANKS.select { |p| inv.fetch(p, 0) > 0 }
        return nil if present.empty?
        present.max_by { |p| inv.fetch(p, 0) }
      end

      def self.any_log_in(inv : Hash(String, Int32)) : String?
        WOOD_LOGS.find { |l| inv.fetch(l, 0) > 0 }
      end

      def self.total_planks(inv : Hash(String, Int32)) : Int32
        WOOD_PLANKS.sum { |p| Math.max(0, inv.fetch(p, 0)) }
      end

      def self.total_logs(inv : Hash(String, Int32)) : Int32
        WOOD_LOGS.sum { |l| Math.max(0, inv.fetch(l, 0)) }
      end

      private def self.pickaxe_block?(clean : String) : Bool
        return true if PICKAXE_BLOCKS.includes?(clean)
        clean.ends_with?("_ore") || clean.ends_with?("_bricks") || clean.starts_with?("deepslate_") || clean.ends_with?("_terracotta")
      end

      private def self.axe_block?(clean : String) : Bool
        return true if AXE_BLOCKS.includes?(clean)
        clean.ends_with?("_log") ||
          clean.ends_with?("_planks") ||
          clean.ends_with?("_wood") ||
          clean.ends_with?("_fence") ||
          clean.ends_with?("_door") ||
          clean.ends_with?("_sign") ||
          clean.ends_with?("_trapdoor")
      end

      private def self.shovel_block?(clean : String) : Bool
        SHOVEL_BLOCKS.includes?(clean)
      end

      def self.snapshot_inventory(bot) : Hash(String, Int32)
        inv = Hash(String, Int32).new(0)
        bot.inventory.player_inventory_slots.each do |slot|
          next if slot.empty?
          inv[slot.name] += slot.count.to_i32
        end
        off = bot.inventory.off_hand
        inv[off.name] += off.count.to_i32 unless off.empty?
        inv
      end

      def self.equip_best_tool(bot, block_name : String) : String?
        inv = snapshot_inventory(bot)
        tool = best_tool_for(block_name, inv)
        return nil unless tool
        bot.inventory.pick(tool) ? tool : nil
      end

      def self.equip_best_weapon(bot) : String?
        inv = snapshot_inventory(bot)
        weapon = best_weapon(inv)
        return nil unless weapon
        bot.inventory.pick(weapon) ? weapon : nil
      end

      def self.pick_scaffold_block(bot) : String?
        inv = snapshot_inventory(bot)
        blk = best_scaffold(inv)
        return nil unless blk
        bot.inventory.pick(blk) ? blk : nil
      end

      def self.pick_disposable_scaffold(bot, reserve_cobble : Int32 = 0) : String?
        inv = snapshot_inventory(bot)
        blk = best_disposable_scaffold(inv, reserve_cobble: reserve_cobble)
        return nil unless blk
        bot.inventory.pick(blk) ? blk : nil
      end

      def self.pick_cobblestone_or_scaffold(bot, cobble_only : Bool = false) : String?
        if bot.inventory.count("cobblestone") > 0 && bot.inventory.pick("cobblestone")
          return "cobblestone"
        end
        return nil if cobble_only
        pick_scaffold_block(bot)
      end
    end
  end
end
