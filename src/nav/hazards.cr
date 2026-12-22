require "./world_view"

module RosegoldDragon
  module Nav
    module Hazards
      HAZARDOUS_BLOCKS = Set{
        "lava",
        "flowing_lava",
        "fire",
        "soul_fire",
        "magma_block",
        "cactus",
        "sweet_berry_bush",
        "campfire",
        "soul_campfire",
        "wither_rose",
        "powder_snow",
      }

      LETHAL_BLOCKS = Set{
        "lava",
        "flowing_lava",
        "fire",
        "soul_fire",
      }

      UNBREAKABLE_BLOCKS = Set{
        "bedrock",
        "barrier",
        "end_portal_frame",
        "end_portal",
        "end_gateway",
        "command_block",
        "chain_command_block",
        "repeating_command_block",
        "structure_block",
        "jigsaw",
        "reinforced_deepslate",
        "obsidian",
        "crying_obsidian",
        "ancient_debris",
        "water",
        "flowing_water",
        "lava",
        "flowing_lava",
        "air",
        "cave_air",
        "void_air",
      }

      SOFT_BLOCKS = Set{
        "dirt",
        "grass_block",
        "coarse_dirt",
        "rooted_dirt",
        "podzol",
        "mycelium",
        "sand",
        "red_sand",
        "gravel",
        "clay",
        "snow_block",
        "soul_sand",
        "soul_soil",
        "farmland",
        "mud",
        "muddy_mangrove_roots",
      }

      STONE_BLOCKS = Set{
        "stone",
        "cobblestone",
        "mossy_cobblestone",
        "andesite",
        "diorite",
        "granite",
        "tuff",
        "sandstone",
        "red_sandstone",
        "coal_ore",
        "iron_ore",
        "copper_ore",
        "gold_ore",
        "netherrack",
        "terracotta",
        "calcite",
        "dripstone_block",
      }

      HARD_BLOCKS = Set{
        "deepslate",
        "cobbled_deepslate",
        "blackstone",
        "basalt",
        "smooth_basalt",
      }

      ADJACENT_OFFSETS = [
        {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
        {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
        {0, -1, 0}, {0, 2, 0},
        {1, -1, 0}, {-1, -1, 0}, {0, -1, 1}, {0, -1, -1},
      ]

      PEEK_OFFSETS = [
        {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}, {0, 1, 0},
      ]

      def self.hazard?(name : String?) : Bool
        return false unless name
        HAZARDOUS_BLOCKS.includes?(name.lchop("minecraft:"))
      end

      def self.lethal?(name : String?) : Bool
        return false unless name
        LETHAL_BLOCKS.includes?(name.lchop("minecraft:"))
      end

      def self.adjacent_penalty(world : WorldView, x : Int32, y : Int32, z : Int32) : Float64
        penalty = 0.0
        ADJACENT_OFFSETS.each do |dx, dy, dz|
          blk = world.block_name(x + dx, y + dy, z + dz)
          next unless blk
          if lethal?(blk)
            penalty += 12.0
          elsif hazard?(blk)
            penalty += 6.0
          end
        end
        penalty
      end

      def self.safe_fall?(drop_blocks : Int32, landing_is_water : Bool) : Bool
        return true if landing_is_water && drop_blocks >= 0
        drop_blocks <= 3
      end

      def self.void?(world : WorldView, y : Int32) : Bool
        y <= world.min_y
      end

      def self.breakable?(name : String?) : Bool
        return false unless name
        clean = name.lchop("minecraft:")
        return false if UNBREAKABLE_BLOCKS.includes?(clean)
        return false if HAZARDOUS_BLOCKS.includes?(clean)
        true
      end

      def self.dig_cost(name : String) : Float64
        clean = name.lchop("minecraft:")
        return 2.5 if SOFT_BLOCKS.includes?(clean) || clean.ends_with?("_leaves")
        return 4.5 if clean.ends_with?("_log") || clean.ends_with?("_planks") || clean.ends_with?("_wood")
        return 6.0 if STONE_BLOCKS.includes?(clean) || clean.ends_with?("_ore")
        return 9.0 if HARD_BLOCKS.includes?(clean) || clean.starts_with?("deepslate_")
        5.5
      end

      def self.safe_to_dig?(world : WorldView, pos : BlockPos) : Bool
        blk = world.block_name(pos)
        return false unless breakable?(blk)
        return false if void?(world, pos.y)

        PEEK_OFFSETS.each do |dx, dy, dz|
          neighbor = world.block_name(pos.x + dx, pos.y + dy, pos.z + dz)
          return false if neighbor && (neighbor == "lava" || neighbor == "flowing_lava")
        end
        true
      end
    end
  end
end
