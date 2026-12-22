require "../nav/hazards"
require "../telemetry/trace"
require "./inventory_mgr"

module RosegoldDragon
  module Skills
    module Safety
      enum InterruptKind
        None
        SwimUp
        EscapeFireLava
        EatLowHP
        RetreatHostile
      end

      HOSTILE_MOBS = Set{
        "zombie",
        "skeleton",
        "creeper",
        "spider",
        "cave_spider",
        "enderman",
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

      def self.evaluate(
        health : Float64,
        food : Int32,
        head_in_water : Bool,
        in_fire_or_lava : Bool,
        nearest_hostile_dist : Float64?,
        has_food : Bool,
        creeper_nearby : Bool = false,
      ) : InterruptKind
        return InterruptKind::EscapeFireLava if in_fire_or_lava
        return InterruptKind::SwimUp if head_in_water
        return InterruptKind::RetreatHostile if creeper_nearby

        if nearest_hostile_dist && nearest_hostile_dist <= 5.0 && health <= 12.0
          return InterruptKind::RetreatHostile
        end

        if has_food && ((health <= 10.0 && food < 20) || food <= 6)
          return InterruptKind::EatLowHP
        end

        InterruptKind::None
      end

      def self.check_and_react(bot, trace : Telemetry::Trace? = nil) : InterruptKind
        return InterruptKind::None unless bot.connected?
        return InterruptKind::None if bot.dead?

        loc = bot.location
        feet = loc.block
        health = bot.health.to_f64
        food = bot.food.to_i32
        head_in_water = bot.world.eye_in_water?(bot.eyes)

        feet_blk = bot.block_at(feet).try(&.name)
        head_blk = bot.block_at(feet.up).try(&.name)
        in_fire_or_lava = Nav::Hazards.lethal?(feet_blk) || Nav::Hazards.lethal?(head_blk)

        nearest_hostile = nil
        nearest_hostile_dist : Float64? = nil
        creeper_nearby = false

        bot.entities.each do |ent|
          etype = ent.type
          next unless etype && HOSTILE_MOBS.includes?(etype)
          dist = (ent.position - loc).length
          creeper_nearby = true if etype == "creeper" && dist <= 5.0
          if nearest_hostile_dist.nil? || dist < nearest_hostile_dist
            nearest_hostile_dist = dist
            nearest_hostile = ent
          end
        end

        inv = InventoryMgr.snapshot_inventory(bot)
        has_food = InventoryMgr.total_food_count(inv) > 0

        kind = evaluate(
          health: health,
          food: food,
          head_in_water: head_in_water,
          in_fire_or_lava: in_fire_or_lava,
          nearest_hostile_dist: nearest_hostile_dist,
          has_food: has_food,
          creeper_nearby: creeper_nearby,
        )

        return InterruptKind::None if kind == InterruptKind::None

        trace.try &.log("interrupt", {
          kind:                 kind.to_s,
          health:               health.round(2),
          food:                 food,
          head_in_water:        head_in_water,
          in_fire_or_lava:      in_fire_or_lava,
          nearest_hostile_dist: nearest_hostile_dist.try(&.round(2)),
          creeper_nearby:       creeper_nearby,
          pos:                  {x: loc.x.round(2), y: loc.y.round(2), z: loc.z.round(2)},
        })

        case kind
        when InterruptKind::SwimUp
          react_swim_up(bot)
        when InterruptKind::EscapeFireLava
          react_escape_fire_lava(bot)
        when InterruptKind::EatLowHP
          react_eat(bot, inv)
        when InterruptKind::RetreatHostile
          react_retreat(bot, nearest_hostile)
        end

        kind
      end

      private def self.react_swim_up(bot) : Nil
        bot.stop_digging
        bot.start_jump
        bot.wait_ticks(12) if bot.connected?
        bot.stop_jump
      end

      private def self.react_escape_fire_lava(bot) : Nil
        bot.stop_digging
        bot.stop_moving
        feet = bot.location.block

        # Find nearest adjacent non-hazard block with solid floor
        offsets = [
          {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
          {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
          {2, 0, 0}, {-2, 0, 0}, {0, 0, 2}, {0, 0, -2},
        ]

        target : Rosegold::Vec3d? = nil
        offsets.each do |dx, dy, dz|
          cand = feet.plus(dx, dy, dz)
          f_blk = bot.block_at(cand).try(&.name)
          h_blk = bot.block_at(cand.up).try(&.name)
          floor_blk = bot.block_at(cand.down).try(&.name)
          next unless f_blk && h_blk && floor_blk
          next if Nav::Hazards.hazard?(f_blk) || Nav::Hazards.hazard?(h_blk) || Nav::Hazards.hazard?(floor_blk)
          next unless Nav::WorldView.non_solid_block?(f_blk) && Nav::WorldView.non_solid_block?(h_blk)
          next if Nav::WorldView.non_solid_block?(floor_blk) && !Nav::WorldView.water_block?(floor_blk)
          target = cand.centered_floor
          break
        end

        bot.start_jump
        if goal = target
          begin
            bot.move_to(goal, stuck_timeout_ticks: 20)
          rescue Rosegold::Physics::MovementStuck
            bot.wait_ticks(4) if bot.connected?
          end
        else
          bot.wait_ticks(8) if bot.connected?
        end
        bot.stop_jump
      end

      private def self.react_eat(bot, inv : Hash(String, Int32)) : Nil
        bot.stop_digging
        bot.wait_tick if bot.connected?

        food_item = InventoryMgr.best_food(inv)
        return unless food_item

        if bot.should_eat?
          begin
            bot.eat!
            return
          rescue
            # Fall back to manual consumption for foods outside Rosegold::Bot#eat! allowlist
          end
        end

        return unless bot.inventory.pick(food_item)
        begin
          bot.start_using_hand(:main_hand)
          bot.wait_ticks(35) if bot.connected?
        ensure
          bot.stop_using_hand if bot.connected?
        end
        bot.wait_tick if bot.connected?
      end

      private def self.react_retreat(bot, hostile) : Nil
        bot.stop_digging
        loc = bot.location
        dx = hostile ? (loc.x - hostile.position.x) : 1.0
        dz = hostile ? (loc.z - hostile.position.z) : 0.0
        len = Math.hypot(dx, dz)
        if len < 0.01
          dx = 1.0
          dz = 0.0
          len = 1.0
        end

        away = Rosegold::Vec3d.new(loc.x + (dx / len) * 6.0, loc.y, loc.z + (dz / len) * 6.0)
        begin
          bot.sprint(true)
          bot.start_jump
          bot.move_to(away, stuck_timeout_ticks: 20)
        rescue Rosegold::Physics::MovementStuck
          bot.wait_ticks(4) if bot.connected?
        ensure
          bot.sprint(false) if bot.connected?
          bot.stop_jump if bot.connected?
        end
      end
    end
  end
end
