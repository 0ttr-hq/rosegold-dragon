require "json"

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

        candidate = rebuild(
          goal: goal_text,
          last_action: action,
          inventory: inv,
          nearby_blocks: blocks,
          nearby_entities: entities,
          recent_outcomes: outcomes,
        )

        # 1. Trim furthest entities first
        while candidate.estimated_tokens > max_tokens && !entities.empty?
          cut = Math.max(1, entities.size // 4)
          entities = entities[0, entities.size - cut]
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes)
        end

        # 2. Trim furthest blocks next
        while candidate.estimated_tokens > max_tokens && !blocks.empty?
          cut = Math.max(1, blocks.size // 4)
          blocks = blocks[0, blocks.size - cut]
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes)
        end

        # 3. Trim oldest action outcomes next
        while candidate.estimated_tokens > max_tokens && !outcomes.empty?
          outcomes.shift
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes)
        end

        # 4. Trim inventory deterministically (smallest stacks, then reverse alphabetical)
        if candidate.estimated_tokens > max_tokens && !inv.empty?
          drop_order = inv.keys.sort_by { |k| {inv[k], k} }
          drop_order.each do |key|
            break if candidate.estimated_tokens <= max_tokens
            inv.delete(key)
            candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes)
          end
        end

        # 5. Trim verbose last_action string if still over budget
        if candidate.estimated_tokens > max_tokens && action && action.bytesize > 80
          action = action[0, 80]
          candidate = rebuild(goal_text, action, inv, blocks, entities, outcomes)
        end

        candidate
      end

      private def rebuild(
        goal : String,
        last_action : String?,
        inventory : Hash(String, Int32),
        nearby_blocks : Array(NearbyBlock),
        nearby_entities : Array(NearbyEntity),
        recent_outcomes : Array(ActionOutcome),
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

      BLOCK_SCAN_RADIUS  =   48
      BLOCK_LIMIT_PER    =    6
      ENTITY_SCAN_RADIUS = 24.0
      ENTITY_LIMIT       =   24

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

        StateSnapshot.new(
          tick: tick,
          goal: goal,
          dimension: bot.world.name,
          time_of_day: Math.max(bot.world.time_of_day, tick),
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
    end
  end
end
