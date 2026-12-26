module RosegoldDragon
  module Nav
    struct BlockPos
      getter x : Int32
      getter y : Int32
      getter z : Int32

      def initialize(@x : Int32, @y : Int32, @z : Int32)
      end

      def plus(dx : Int32, dy : Int32, dz : Int32) : BlockPos
        BlockPos.new(@x + dx, @y + dy, @z + dz)
      end

      def manhattan(other : BlockPos) : Int32
        (@x - other.x).abs + (@y - other.y).abs + (@z - other.z).abs
      end

      def euclid(other : BlockPos) : Float64
        dx = (@x - other.x).to_f64
        dy = (@y - other.y).to_f64
        dz = (@z - other.z).to_f64
        Math.sqrt(dx * dx + dy * dy + dz * dz)
      end

      def ==(other : BlockPos) : Bool
        @x == other.x && @y == other.y && @z == other.z
      end

      def_hash @x, @y, @z

      def to_s(io : IO) : Nil
        io << "(" << @x << ", " << @y << ", " << @z << ")"
      end
    end

    abstract class WorldView
      NON_SOLID_BLOCKS = Set{
        "air",
        "cave_air",
        "void_air",
        "water",
        "flowing_water",
        "lava",
        "flowing_lava",
        "short_grass",
        "tall_grass",
        "grass",
        "fern",
        "large_fern",
        "dead_bush",
        "dandelion",
        "poppy",
        "blue_orchid",
        "allium",
        "azure_bluet",
        "red_tulip",
        "orange_tulip",
        "white_tulip",
        "pink_tulip",
        "oxeye_daisy",
        "cornflower",
        "lily_of_the_valley",
        "sunflower",
        "lilac",
        "rose_bush",
        "peony",
        "pink_petals",
        "wildflowers",
        "leaf_litter",
        "snow",
        "vine",
        "glow_lichen",
        "torch",
        "wall_torch",
        "soul_torch",
        "soul_wall_torch",
        "redstone_torch",
        "redstone_wall_torch",
        "sugar_cane",
        "kelp",
        "kelp_plant",
        "seagrass",
        "tall_seagrass",
        "wheat",
        "carrots",
        "potatoes",
        "beetroots",
        "rail",
        "powered_rail",
        "detector_rail",
        "activator_rail",
        "redstone_wire",
        "tripwire",
        "string",
        "lever",
        "cobweb",
        "fire",
        "soul_fire",
        "nether_portal",
        "sweet_berry_bush",
        "wither_rose",
        "powder_snow",
        "brown_mushroom",
        "red_mushroom",
        "crimson_fungus",
        "warped_fungus",
        "nether_sprouts",
        "crimson_roots",
        "warped_roots",
        "hanging_roots",
        "moss_carpet",
        "pale_moss_carpet",
        "bamboo_sapling",
      }

      NON_SOLID_SUFFIXES = [
        "_carpet",
        "_button",
        "_pressure_plate",
        "_sign",
        "_hanging_sign",
        "_banner",
        "_sapling",
      ]

      WATER_BLOCKS = Set{
        "water",
        "flowing_water",
        "kelp",
        "kelp_plant",
        "seagrass",
        "tall_seagrass",
      }

      def self.non_solid_block?(name : String) : Bool
        clean = name.lchop("minecraft:")
        return true if NON_SOLID_BLOCKS.includes?(clean)
        NON_SOLID_SUFFIXES.any? { |suffix| clean.ends_with?(suffix) }
      end

      def self.water_block?(name : String) : Bool
        WATER_BLOCKS.includes?(name.lchop("minecraft:"))
      end

      abstract def block_name(x : Int32, y : Int32, z : Int32) : String?
      abstract def min_y : Int32
      abstract def max_y : Int32

      def block_name(pos : BlockPos) : String?
        block_name(pos.x, pos.y, pos.z)
      end

      def solid?(x : Int32, y : Int32, z : Int32) : Bool
        return false if y < min_y || y > max_y
        name = block_name(x, y, z)
        return false unless name
        !WorldView.non_solid_block?(name)
      end

      def solid?(pos : BlockPos) : Bool
        solid?(pos.x, pos.y, pos.z)
      end

      def passable?(x : Int32, y : Int32, z : Int32) : Bool
        return false if y < min_y || y > max_y
        name = block_name(x, y, z)
        return false unless name
        WorldView.non_solid_block?(name)
      end

      def passable?(pos : BlockPos) : Bool
        passable?(pos.x, pos.y, pos.z)
      end

      def water?(x : Int32, y : Int32, z : Int32) : Bool
        return false if y < min_y || y > max_y
        name = block_name(x, y, z)
        return false unless name
        WorldView.water_block?(name)
      end

      def water?(pos : BlockPos) : Bool
        water?(pos.x, pos.y, pos.z)
      end
    end

    class InMemoryWorldView < WorldView
      getter ground_y : Int32
      getter min_y : Int32
      getter max_y : Int32

      def initialize(
        @ground_y : Int32 = 63,
        @min_y : Int32 = -64,
        @max_y : Int32 = 319,
        @ground_block : String = "stone",
      )
        @blocks = Hash(BlockPos, String?).new
      end

      def set(x : Int32, y : Int32, z : Int32, name : String?) : self
        @blocks[BlockPos.new(x, y, z)] = name
        self
      end

      def set(pos : BlockPos, name : String?) : self
        @blocks[pos] = name
        self
      end

      def fill(x1 : Int32, y1 : Int32, z1 : Int32, x2 : Int32, y2 : Int32, z2 : Int32, name : String?) : self
        xa, xb = x1 <= x2 ? {x1, x2} : {x2, x1}
        ya, yb = y1 <= y2 ? {y1, y2} : {y2, y1}
        za, zb = z1 <= z2 ? {z1, z2} : {z2, z1}
        (xa..xb).each do |x|
          (ya..yb).each do |y|
            (za..zb).each do |z|
              @blocks[BlockPos.new(x, y, z)] = name
            end
          end
        end
        self
      end

      def block_name(x : Int32, y : Int32, z : Int32) : String?
        return nil if y < @min_y || y > @max_y
        pos = BlockPos.new(x, y, z)
        return @blocks[pos] if @blocks.has_key?(pos)
        y <= @ground_y ? @ground_block : "air"
      end
    end

    {% if @top_level.has_constant?("Rosegold") %}
      class RosegoldWorldView < WorldView
        def initialize(@bot : Rosegold::Bot)
        end

        def block_name(x : Int32, y : Int32, z : Int32) : String?
          @bot.block_at(Rosegold::Vec3i.new(x, y, z)).try(&.name)
        end

        def min_y : Int32
          @bot.world.min_y
        end

        def max_y : Int32
          @bot.world.min_y + @bot.world.world_height - 1
        end
      end
    {% end %}
  end
end
