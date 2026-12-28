require "json"
require "./memory"
require "../skills/inventory_mgr"

module RosegoldDragon
  module Brain
    struct Vec3Data
      include JSON::Serializable

      getter x : Float64
      getter y : Float64
      getter z : Float64

      def initialize(@x : Float64, @y : Float64, @z : Float64)
      end
    end

    struct NearbyBlock
      include JSON::Serializable

      getter name : String
      getter x : Int32
      getter y : Int32
      getter z : Int32
      getter dist : Float64

      def initialize(@name : String, @x : Int32, @y : Int32, @z : Int32, @dist : Float64)
      end
    end

    struct NearbyEntity
      include JSON::Serializable

      getter id : Int64
      getter type : String
      getter x : Float64
      getter y : Float64
      getter z : Float64
      getter dist : Float64

      def initialize(
        @id : Int64,
        @type : String,
        @x : Float64,
        @y : Float64,
        @z : Float64,
        @dist : Float64,
      )
      end
    end

    struct ActionOutcome
      include JSON::Serializable

      getter turn : Int32
      getter tool : String
      getter ok : Bool
      getter summary : String

      def initialize(@turn : Int32, @tool : String, @ok : Bool, @summary : String)
      end
    end

    struct StateSnapshot
      include JSON::Serializable

      getter tick : Int64
      getter goal : String
      getter dimension : String
      getter time_of_day : Int64
      getter pos : Vec3Data
      getter health : Float64
      getter food : Int32
      getter saturation : Float64
      getter stuck : Bool
      getter in_shelter : Bool
      getter last_action : String?
      getter inventory : Hash(String, Int32)
      getter nearby_blocks : Array(NearbyBlock)
      getter nearby_entities : Array(NearbyEntity)
      getter recent_outcomes : Array(ActionOutcome)

      @[JSON::Field(emit_null: false)]
      getter phase : String? = nil

      @[JSON::Field(emit_null: false)]
      getter progress : Hash(String, JSON::Any)? = nil

      @[JSON::Field(emit_null: false)]
      getter memory : Memory? = nil

      @[JSON::Field(emit_null: false)]
      getter threats : Array(NearbyEntity)? = nil

      @[JSON::Field(emit_null: false)]
      getter others : Hash(String, Int32)? = nil

      @[JSON::Field(emit_null: false)]
      getter other_stacks : Int32? = nil

      def initialize(
        @tick : Int64,
        @goal : String,
        @dimension : String,
        @time_of_day : Int64,
        @pos : Vec3Data,
        @health : Float64,
        @food : Int32,
        @saturation : Float64,
        @stuck : Bool,
        @last_action : String?,
        @inventory : Hash(String, Int32),
        @nearby_blocks : Array(NearbyBlock),
        @nearby_entities : Array(NearbyEntity),
        @recent_outcomes : Array(ActionOutcome),
        @in_shelter : Bool = false,
        @phase : String? = nil,
        @progress : Hash(String, JSON::Any)? = nil,
        @memory : Memory? = nil,
        @threats : Array(NearbyEntity)? = nil,
        @others : Hash(String, Int32)? = nil,
        @other_stacks : Int32? = nil,
      )
      end

      def estimated_tokens : Int32
        (to_json.bytesize + 3) // 4
      end

      def bounded(max_tokens : Int32 = 2000) : StateSnapshot
        return self if estimated_tokens <= max_tokens

        entities = @nearby_entities.sort_by { |e| {e.dist, e.id} }
        blocks = @nearby_blocks.sort_by { |b| {b.dist, b.x, b.y, b.z} }
        outcomes = @recent_outcomes.dup
        inv = @inventory.dup
        action = @last_action
        goal_text = @goal
        threats_arr = @threats.try { |list| list.sort_by { |e| {e.dist, e.id} } }
        others_map = @others.try(&.dup)

        candidate = rebuild(
          goal: goal_text,
          last_action: action,
          inventory: inv,
          nearby_blocks: blocks,
          nearby_entities: entities,
          recent_outcomes: outcomes,
          threats: threats_arr,
          others: others_map,
        )

        # 1. Trim others (and furthest nearby_entities for M0/M1) first
        if others_map && candidate.estimated_tokens > max_tokens && !others_map.empty?
          drop_order = others_map.keys.sort_by { |k| {others_map[k], k} }
          drop_order.each do |key|
            break if candidate.estimated_tokens <= max_tokens
            others_map.delete(key)
            candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
          end
        end

        while candidate.estimated_tokens > max_tokens && !entities.empty?
          cut = Math.max(1, entities.size // 4)
          entities = entities[0, entities.size - cut]
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
        end

        # 2. Trim furthest nearby_blocks next
        while candidate.estimated_tokens > max_tokens && !blocks.empty?
          cut = Math.max(1, blocks.size // 4)
          blocks = blocks[0, blocks.size - cut]
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
        end

        # 3. Trim furthest threats next
        if threats_arr
          while candidate.estimated_tokens > max_tokens && !threats_arr.empty?
            cut = Math.max(1, threats_arr.size // 4)
            threats_arr = threats_arr[0, threats_arr.size - cut]
            candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
          end
        end

        # 4. Trim oldest action outcomes next
        while candidate.estimated_tokens > max_tokens && !outcomes.empty?
          outcomes.shift
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
        end

        # 5. Trim inventory deterministically (smallest stacks, then alphabetical)
        if candidate.estimated_tokens > max_tokens && !inv.empty?
          drop_order = inv.keys.sort_by { |k| {inv[k], k} }
          drop_order.each do |key|
            break if candidate.estimated_tokens <= max_tokens
            inv.delete(key)
            candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
          end
        end

        # 6. Trim verbose last_action string (then nil if still over budget)
        if candidate.estimated_tokens > max_tokens && action && action.bytesize > 80
          action = action[0, 80]
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
        end
        if candidate.estimated_tokens > max_tokens && !action.nil?
          action = nil
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes, threats_arr, others_map)
        end

        # Never trim phase, progress, memory, vitals, position, dimension, or goal.
        candidate
      end

      private def rebuild(
        goal : String,
        last_action : String?,
        inventory : Hash(String, Int32),
        nearby_blocks : Array(NearbyBlock),
        nearby_entities : Array(NearbyEntity),
        recent_outcomes : Array(ActionOutcome),
        threats : Array(NearbyEntity)?,
        others : Hash(String, Int32)?,
      ) : StateSnapshot
        StateSnapshot.new(
          tick: @tick,
          goal: goal,
          dimension: @dimension,
          time_of_day: @time_of_day,
          pos: @pos,
          health: @health,
          food: @food,
          saturation: @saturation,
          stuck: @stuck,
          last_action: last_action,
          inventory: inventory,
          nearby_blocks: nearby_blocks,
          nearby_entities: nearby_entities,
          recent_outcomes: recent_outcomes,
          in_shelter: @in_shelter,
          phase: @phase,
          progress: @progress,
          memory: @memory,
          threats: threats,
          others: others,
          other_stacks: @other_stacks,
        )
      end
    end

    module SnapshotBuilder
      KEY_BLOCKS = [
        "oak_log",
        "spruce_log",
        "birch_log",
        "acacia_log",
        "dark_oak_log",
        "jungle_log",
        "stone",
        "cobblestone",
        "coal_ore",
        "crafting_table",
        "furnace",
        "water",
        "lava",
      ]

      PHASE_KEY_BLOCKS = {
        "m2.s0_base_kit" => [
          "oak_log", "spruce_log", "birch_log", "stone", "cobblestone",
          "coal_ore", "crafting_table", "furnace", "sweet_berry_bush", "water",
        ],
        "m2.s1_iron" => [
          "iron_ore", "deepslate_iron_ore", "coal_ore", "stone", "cobblestone",
          "furnace", "crafting_table", "lava", "water", "gravel",
        ],
        "m2.s2_kit" => [
          "gravel", "iron_ore", "deepslate_iron_ore", "stone", "cobblestone",
          "crafting_table", "furnace", "water", "lava", "obsidian",
        ],
        "m2.s3_portal" => [
          "lava", "water", "obsidian", "nether_portal", "gravel",
          "cobblestone", "crafting_table", "furnace",
        ],
        "m2.s4_enter" => [
          "nether_portal", "obsidian", "lava", "netherrack", "nether_bricks",
          "magma_block", "soul_sand",
        ],
        "m2.s5_fortress" => [
          "nether_bricks", "spawner", "nether_portal", "obsidian", "lava",
          "netherrack", "soul_sand", "magma_block", "polished_blackstone_bricks",
          "gilded_blackstone",
        ],
        "m2.s6_rods" => [
          "spawner", "nether_bricks", "nether_portal", "lava", "netherrack",
          "soul_sand", "magma_block", "obsidian",
        ],
        "m2.s7_pearls" => [
          "warped_nylium", "nether_portal", "nether_bricks", "nether_gold_ore",
          "lava", "netherrack", "soul_sand", "magma_block", "obsidian",
        ],
      }

      THREAT_ENTITY_TYPES = Set{
        "blaze",
        "ghast",
        "hoglin",
        "piglin",
        "piglin_brute",
        "wither_skeleton",
        "zombified_piglin",
        "magma_cube",
        "fireball",
        "small_fireball",
        "wither_skull",
        "enderman",
        "zombie",
        "skeleton",
        "creeper",
        "spider",
        "cave_spider",
        "witch",
        "drowned",
        "husk",
        "stray",
        "pillager",
        "vindicator",
        "phantom",
        "slime",
        "bogged",
        "breeze",
        "silverfish",
        "zombie_villager",
      }

      CORE_M2_ITEMS = Set{
        "iron_ingot",
        "raw_iron",
        "iron_pickaxe",
        "iron_sword",
        "stone_pickaxe",
        "stone_sword",
        "wooden_pickaxe",
        "diamond_pickaxe",
        "diamond_sword",
        "bucket",
        "water_bucket",
        "lava_bucket",
        "flint_and_steel",
        "flint",
        "gravel",
        "shield",
        "cobblestone",
        "netherrack",
        "obsidian",
        "crafting_table",
        "furnace",
        "coal",
        "charcoal",
        "torch",
        "stick",
        "blaze_rod",
        "ender_pearl",
        "gold_ingot",
        "nether_gold_ore",
        "raw_gold",
      }

      EARLY_M2_PHASES = Set{"m2.s0_base_kit", "m2.s1_iron", "m2.s2_kit"}

      PRIORITY_ORDER = [
        "blaze_rod",
        "ender_pearl",
        "flint_and_steel",
        "water_bucket",
        "lava_bucket",
        "bucket",
        "iron_pickaxe",
        "shield",
        "iron_sword",
        "stone_pickaxe",
        "stone_sword",
        "iron_ingot",
        "raw_iron",
        "flint",
        "obsidian",
        "cobblestone",
        "furnace",
        "crafting_table",
        "gravel",
        "torch",
        "coal",
        "charcoal",
        "stick",
        "gold_ingot",
        "raw_gold",
        "netherrack",
        "wooden_pickaxe",
      ]

      BLOCK_SCAN_RADIUS     =   48
      BLOCK_LIMIT_PER       =    6
      PHASE_BLOCK_LIMIT_PER =    4
      PHASE_BLOCK_TOTAL     =   24
      ENTITY_SCAN_RADIUS    = 24.0
      M2_ENTITY_SCAN_RADIUS = 48.0
      ENTITY_LIMIT          =   24
      MAX_THREATS           =    8
      MAX_INVENTORY_M2      =   20
      MAX_OUTCOMES_M2       =    5
      MAX_OUTCOME_CHARS_M2  =  120

      def self.compute_time_of_day(dimension : String, world_time_of_day : Int64, tick : Int64) : Int64
        if dimension.lchop("minecraft:") == "overworld"
          Math.max(world_time_of_day, tick)
        else
          0_i64
        end
      end

      def self.key_blocks_for_phase(phase : String) : Array(String)
        PHASE_KEY_BLOCKS[phase]? || KEY_BLOCKS.first(10)
      end

      def self.split_entities(
        entities : Array(NearbyEntity),
        max_threats : Int32 = MAX_THREATS,
      ) : {Array(NearbyEntity), Hash(String, Int32)}
        threats = [] of NearbyEntity
        others = Hash(String, Int32).new(0)

        entities.each do |ent|
          clean = ent.type.lchop("minecraft:").downcase
          if THREAT_ENTITY_TYPES.includes?(clean)
            threats << ent
          else
            others[clean] += 1
          end
        end

        threats.sort_by! { |e| {e.dist, e.id} }
        threats = threats.first(max_threats) if threats.size > max_threats
        {threats, others}
      end

      def self.filter_inventory_for_phase(
        inv : Hash(String, Int32),
        phase : String,
        max_items : Int32 = MAX_INVENTORY_M2,
      ) : {Hash(String, Int32), Int32}
        relevant = Hash(String, Int32).new
        other_stacks = 0
        include_wood = EARLY_M2_PHASES.includes?(phase)

        inv.each do |raw_name, count|
          next if count <= 0
          name = raw_name.lchop("minecraft:")
          is_relevant = CORE_M2_ITEMS.includes?(name) ||
                        Skills::InventoryMgr::FOOD_ITEM_SET.includes?(name) ||
                        (include_wood && (name.ends_with?("_log") || name.ends_with?("_planks")))
          if is_relevant
            relevant[name] = relevant.fetch(name, 0) + count
          else
            other_stacks += (count + 63) // 64
          end
        end

        if relevant.size <= max_items
          return {relevant, other_stacks}
        end

        ordered = relevant.keys.sort_by do |name|
          idx = PRIORITY_ORDER.index(name)
          tier = if idx
                   0
                 elsif Skills::InventoryMgr::FOOD_ITEM_SET.includes?(name)
                   1
                 else
                   2
                 end
          rank = idx || Int32::MAX
          {tier, rank, -relevant[name], name}
        end

        kept = Hash(String, Int32).new
        ordered.each_with_index do |name, i|
          if i < max_items
            kept[name] = relevant[name]
          else
            other_stacks += (relevant[name] + 63) // 64
          end
        end

        {kept, other_stacks}
      end

      def self.truncate_outcomes(
        outcomes : Array(ActionOutcome),
        limit : Int32 = MAX_OUTCOMES_M2,
        max_chars : Int32 = MAX_OUTCOME_CHARS_M2,
      ) : Array(ActionOutcome)
        outcomes.last(limit).map do |o|
          summary = o.summary.size > max_chars ? o.summary[0, max_chars] : o.summary
          ActionOutcome.new(o.turn, o.tool, o.ok, summary)
        end
      end

      def self.from_bot(
        bot,
        *,
        tick : Int64,
        goal : String,
        last_action : String?,
        recent_outcomes : Array(ActionOutcome),
        stuck : Bool,
        in_shelter : Bool = false,
      ) : StateSnapshot
        loc = bot.location
        pos = Vec3Data.new(loc.x.round(2), loc.y.round(2), loc.z.round(2))

        inv = Hash(String, Int32).new(0)
        bot.inventory.player_inventory_slots.each do |slot|
          next if slot.empty?
          inv[slot.name] += slot.count.to_i32
        end

        blocks = [] of NearbyBlock
        KEY_BLOCKS.each do |block_name|
          found = bot.find_blocks(block_name, radius: BLOCK_SCAN_RADIUS, limit: BLOCK_LIMIT_PER)
          found.each do |snap|
            dx = (snap.position.x + 0.5) - loc.x
            dy = (snap.position.y + 0.5) - loc.y
            dz = (snap.position.z + 0.5) - loc.z
            dist = Math.sqrt(dx * dx + dy * dy + dz * dz).round(2)
            blocks << NearbyBlock.new(
              name: snap.name,
              x: snap.position.x,
              y: snap.position.y,
              z: snap.position.z,
              dist: dist,
            )
          end
        end
        blocks.sort_by! { |b| {b.dist, b.x, b.y, b.z} }

        entities = [] of NearbyEntity
        bot.entities.each do |ent|
          dx = ent.position.x - loc.x
          dy = ent.position.y - loc.y
          dz = ent.position.z - loc.z
          dist = Math.sqrt(dx * dx + dy * dy + dz * dz)
          next if dist > ENTITY_SCAN_RADIUS
          entities << NearbyEntity.new(
            id: ent.id.to_i64,
            type: ent.type || "unknown",
            x: ent.position.x.round(2),
            y: ent.position.y.round(2),
            z: ent.position.z.round(2),
            dist: dist.round(2),
          )
        end
        entities.sort_by! { |e| {e.dist, e.id} }
        entities = entities.first(ENTITY_LIMIT) if entities.size > ENTITY_LIMIT

        dim = bot.world.name
        StateSnapshot.new(
          tick: tick,
          goal: goal,
          dimension: dim,
          time_of_day: compute_time_of_day(dim, bot.world.time_of_day, tick),
          pos: pos,
          health: bot.health.to_f64.round(2),
          food: bot.food.to_i32,
          saturation: bot.saturation.to_f64.round(2),
          stuck: stuck,
          last_action: last_action,
          inventory: inv,
          nearby_blocks: blocks,
          nearby_entities: entities,
          recent_outcomes: recent_outcomes.last(8),
          in_shelter: in_shelter,
        )
      end

      def self.from_bot_m2(
        bot,
        *,
        tick : Int64,
        goal : String,
        phase : String,
        progress : Hash(String, JSON::Any),
        memory : Memory,
        last_action : String?,
        recent_outcomes : Array(ActionOutcome),
        stuck : Bool,
        in_shelter : Bool = false,
      ) : StateSnapshot
        loc = bot.location
        pos = Vec3Data.new(loc.x.round(2), loc.y.round(2), loc.z.round(2))

        full_inv = Skills::InventoryMgr.snapshot_inventory(bot)
        filtered_inv, other_stacks = filter_inventory_for_phase(full_inv, phase)

        blocks = [] of NearbyBlock
        key_blocks_for_phase(phase).each do |block_name|
          found = bot.find_blocks(block_name, radius: BLOCK_SCAN_RADIUS, limit: PHASE_BLOCK_LIMIT_PER)
          found.each do |snap|
            dx = (snap.position.x + 0.5) - loc.x
            dy = (snap.position.y + 0.5) - loc.y
            dz = (snap.position.z + 0.5) - loc.z
            dist = Math.sqrt(dx * dx + dy * dy + dz * dz).round(2)
            blocks << NearbyBlock.new(
              name: snap.name,
              x: snap.position.x,
              y: snap.position.y,
              z: snap.position.z,
              dist: dist,
            )
          end
        end
        blocks.sort_by! { |b| {b.dist, b.x, b.y, b.z} }
        blocks = blocks.first(PHASE_BLOCK_TOTAL) if blocks.size > PHASE_BLOCK_TOTAL

        dim = bot.world.name
        scan_radius = dim.lchop("minecraft:") == "the_nether" ? M2_ENTITY_SCAN_RADIUS : ENTITY_SCAN_RADIUS
        raw_entities = [] of NearbyEntity
        bot.entities.each do |ent|
          dx = ent.position.x - loc.x
          dy = ent.position.y - loc.y
          dz = ent.position.z - loc.z
          dist = Math.sqrt(dx * dx + dy * dy + dz * dz)
          next if dist > scan_radius
          raw_entities << NearbyEntity.new(
            id: ent.id.to_i64,
            type: ent.type || "unknown",
            x: ent.position.x.round(2),
            y: ent.position.y.round(2),
            z: ent.position.z.round(2),
            dist: dist.round(2),
          )
        end
        threats, others = split_entities(raw_entities)

        StateSnapshot.new(
          tick: tick,
          goal: goal,
          dimension: dim,
          time_of_day: compute_time_of_day(dim, bot.world.time_of_day, tick),
          pos: pos,
          health: bot.health.to_f64.round(2),
          food: bot.food.to_i32,
          saturation: bot.saturation.to_f64.round(2),
          stuck: stuck,
          last_action: last_action,
          inventory: filtered_inv,
          nearby_blocks: blocks,
          nearby_entities: [] of NearbyEntity,
          recent_outcomes: truncate_outcomes(recent_outcomes),
          in_shelter: in_shelter,
          phase: phase,
          progress: progress,
          memory: memory.dup,
          threats: threats,
          others: others,
          other_stacks: other_stacks,
        )
      end
    end
  end
end
