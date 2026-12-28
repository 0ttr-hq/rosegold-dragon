require "./world_view"

module RosegoldDragon
  module Nav
    module Hazards
      struct Profile
        getter dimension : String
        getter lethal_blocks : Set(String)
        getter hazard_blocks : Set(String)
        getter slow_blocks : Set(String)
        getter slow_cost_multiplier : Float64
        getter drop_edge_cost_multiplier : Float64
        getter drop_edge_threshold : Int32
        getter portal_passable : Bool
        getter adjacent_lethal_penalty : Float64
        getter adjacent_hazard_penalty : Float64
        getter deep_water_cost_multiplier : Float64
        getter deep_water_threshold : Int32

        def initialize(
          @dimension : String,
          @lethal_blocks : Set(String),
          @hazard_blocks : Set(String),
          @slow_blocks : Set(String),
          @slow_cost_multiplier : Float64,
          @drop_edge_cost_multiplier : Float64,
          @drop_edge_threshold : Int32,
          @portal_passable : Bool,
          @adjacent_lethal_penalty : Float64,
          @adjacent_hazard_penalty : Float64,
          @deep_water_cost_multiplier : Float64 = 1.0,
          @deep_water_threshold : Int32 = 2,
        )
        end
      end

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

      NETHER_LETHAL_BLOCKS = Set{
        "lava",
        "flowing_lava",
        "fire",
        "soul_fire",
        "magma_block",
      }

      NETHER_SLOW_BLOCKS = Set{
        "soul_sand",
        "soul_soil",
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

      SIX_FACE_OFFSETS = [
        {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}, {0, 1, 0}, {0, -1, 0},
      ]

      CARDINAL_XZ = [{1, 0}, {-1, 0}, {0, 1}, {0, -1}]

      OVERWORLD_PROFILE = Profile.new(
        dimension: "overworld",
        lethal_blocks: LETHAL_BLOCKS,
        hazard_blocks: HAZARDOUS_BLOCKS,
        slow_blocks: Set(String).new,
        slow_cost_multiplier: 1.0,
        drop_edge_cost_multiplier: 1.0,
        drop_edge_threshold: 3,
        portal_passable: true,
        adjacent_lethal_penalty: 12.0,
        adjacent_hazard_penalty: 6.0,
        deep_water_cost_multiplier: 6.0,
        deep_water_threshold: 2,
      )

      NETHER_PROFILE = Profile.new(
        dimension: "the_nether",
        lethal_blocks: NETHER_LETHAL_BLOCKS,
        hazard_blocks: HAZARDOUS_BLOCKS,
        slow_blocks: NETHER_SLOW_BLOCKS,
        slow_cost_multiplier: 2.0,
        drop_edge_cost_multiplier: 3.0,
        drop_edge_threshold: 3,
        portal_passable: true,
        adjacent_lethal_penalty: 18.0,
        adjacent_hazard_penalty: 8.0,
        deep_water_cost_multiplier: 1.0,
        deep_water_threshold: 2,
      )

      def self.profile(dimension : String = "overworld") : Profile
        if dimension.lchop("minecraft:") == "the_nether"
          NETHER_PROFILE
        else
          OVERWORLD_PROFILE
        end
      end

      def self.hazard?(name : String?) : Bool
        return false unless name
        HAZARDOUS_BLOCKS.includes?(name.lchop("minecraft:"))
      end

      def self.lethal?(name : String?) : Bool
        return false unless name
        LETHAL_BLOCKS.includes?(name.lchop("minecraft:"))
      end

      def self.near_deep_drop?(world : WorldView, pos : BlockPos, threshold : Int32 = 3) : Bool
        CARDINAL_XZ.any? do |dx, dz|
          nx = pos.x + dx
          nz = pos.z + dz
          open_depth = 0
          found_solid = false

          (1..(threshold + 1)).each do |depth|
            check_y = pos.y - depth
            if check_y <= world.min_y
              open_depth = threshold + 1
              break
            end
            blk = world.block_name(nx, check_y, nz)
            break unless blk
            clean = blk.lchop("minecraft:")
            if clean == "lava" || clean == "flowing_lava"
              open_depth = threshold + 1
              break
            end
            if world.solid?(nx, check_y, nz) && !hazard?(clean)
              found_solid = true
              break
            end
            open_depth += 1
          end

          !found_solid && open_depth > threshold
        end
      end

      def self.water_depth(world : WorldView, pos : BlockPos, max_check : Int32 = 8) : Int32
        return 0 if !world.water?(pos) && !world.water?(pos.plus(0, 1, 0))

        depth = 0
        0.upto(max_check - 1) do |dy|
          break unless world.water?(pos.plus(0, -dy, 0))
          depth += 1
        end
        1.upto(max_check) do |dy|
          break unless world.water?(pos.plus(0, dy, 0))
          depth += 1
        end
        depth
      end

      def self.step_cost_multiplier(world : WorldView, pos : BlockPos, profile : Profile) : Float64
        mult = 1.0

        unless profile.slow_blocks.empty?
          floor_blk = world.block_name(pos.x, pos.y - 1, pos.z).try(&.lchop("minecraft:"))
          feet_blk = world.block_name(pos.x, pos.y, pos.z).try(&.lchop("minecraft:"))
          if (floor_blk && profile.slow_blocks.includes?(floor_blk)) ||
             (feet_blk && profile.slow_blocks.includes?(feet_blk))
            mult *= profile.slow_cost_multiplier
          end
        end

        if profile.deep_water_cost_multiplier > 1.0
          depth = water_depth(world, pos, profile.deep_water_threshold + 1)
          if depth >= profile.deep_water_threshold
            mult *= profile.deep_water_cost_multiplier
            mult *= 2.0 if world.water?(pos.plus(0, 1, 0))
          end
        end

        if profile.drop_edge_cost_multiplier > 1.0 && near_deep_drop?(world, pos, profile.drop_edge_threshold)
          mult *= profile.drop_edge_cost_multiplier
        end

        mult
      end

      def self.adjacent_penalty(
        world : WorldView,
        x : Int32,
        y : Int32,
        z : Int32,
        profile : Profile? = nil,
      ) : Float64
        lethal_set = profile ? profile.lethal_blocks : LETHAL_BLOCKS
        hazard_set = profile ? profile.hazard_blocks : HAZARDOUS_BLOCKS
        lethal_pen = profile ? profile.adjacent_lethal_penalty : 12.0
        hazard_pen = profile ? profile.adjacent_hazard_penalty : 6.0

        penalty = 0.0
        ADJACENT_OFFSETS.each do |dx, dy, dz|
          blk = world.block_name(x + dx, y + dy, z + dz)
          next unless blk
          clean = blk.lchop("minecraft:")
          if lethal_set.includes?(clean)
            penalty += lethal_pen
          elsif hazard_set.includes?(clean)
            penalty += hazard_pen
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

        SIX_FACE_OFFSETS.each do |dx, dy, dz|
          neighbor = world.block_name(pos.x + dx, pos.y + dy, pos.z + dz)
          next unless neighbor
          clean = neighbor.lchop("minecraft:")
          return false if clean == "lava" || clean == "flowing_lava" || WorldView.water_block?(clean)
        end
        true
      end
    end
  end
end
