require "../nav/world_view"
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
        SidestepFireball
        GhastCover
        PillarThreat
        TunnelWitherSkeleton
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

      NETHER_HOSTILE_MOBS = Set{
        "blaze",
        "ghast",
        "hoglin",
        "piglin_brute",
        "wither_skeleton",
        "magma_cube",
        "skeleton",
      }

      FIREBALL_ENTITIES = Set{"fireball", "small_fireball"}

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

      def self.closing_projectile?(
        bot_x : Float64,
        bot_y : Float64,
        bot_z : Float64,
        proj_x : Float64,
        proj_y : Float64,
        proj_z : Float64,
        vel_x : Float64,
        vel_y : Float64,
        vel_z : Float64,
        max_dist : Float64 = 32.0,
        min_closing_speed : Float64 = 0.05,
      ) : Bool
        dx = bot_x - proj_x
        dy = bot_y - proj_y
        dz = bot_z - proj_z
        dist = Math.sqrt(dx * dx + dy * dy + dz * dz)
        return false if dist <= 0.001 || dist > max_dist

        dot = (dx * vel_x + dy * vel_y + dz * vel_z) / dist
        dot >= min_closing_speed
      end

      def self.sidestep_vector(
        bot_x : Float64,
        bot_z : Float64,
        proj_x : Float64,
        proj_z : Float64,
        distance : Float64 = 3.0,
      ) : {Float64, Float64}
        dx = proj_x - bot_x
        dz = proj_z - bot_z
        len = Math.hypot(dx, dz)
        if len < 0.001
          return {distance, 0.0}
        end
        # Perpendicular horizontal vector
        {-dz / len * distance, dx / len * distance}
      end

      def self.in_open?(world : Nav::WorldView, feet : Nav::BlockPos) : Bool
        # Open if overhead lacks a solid roof within 3 blocks and at least 2 cardinal sides are open
        has_roof = (2..3).any? { |dy| world.solid?(feet.x, feet.y + dy, feet.z) }
        return false if has_roof

        open_sides = [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].count do |dx, dz|
          world.passable?(feet.x + dx, feet.y, feet.z + dz) &&
            world.passable?(feet.x + dx, feet.y + 1, feet.z + dz)
        end
        open_sides >= 2
      end

      def self.evaluate_nether(
        dimension : String,
        health : Float64,
        food : Int32,
        in_fire_or_lava : Bool,
        has_food : Bool,
        fireball_closing : Bool = false,
        ghast_in_open : Bool = false,
        hoglin_or_brute_dist : Float64? = nil,
        wither_skeleton_dist : Float64? = nil,
        nearest_hostile_dist : Float64? = nil,
        on_fire : Bool = false,
      ) : InterruptKind
        return InterruptKind::None unless dimension.lchop("minecraft:") == "the_nether"
        return InterruptKind::EscapeFireLava if in_fire_or_lava
        return InterruptKind::SidestepFireball if fireball_closing
        return InterruptKind::GhastCover if ghast_in_open
        return InterruptKind::PillarThreat if hoglin_or_brute_dist && hoglin_or_brute_dist <= 8.0
        return InterruptKind::TunnelWitherSkeleton if wither_skeleton_dist && wither_skeleton_dist <= 6.0

        if has_food && ((on_fire && food < 20) || (health <= 10.0 && food < 20) || food <= 6)
          return InterruptKind::EatLowHP
        end

        if nearest_hostile_dist && nearest_hostile_dist <= 5.0 && health <= 12.0
          return InterruptKind::RetreatHostile
        end

        InterruptKind::None
      end

      def self.check_and_react(bot, trace : Telemetry::Trace? = nil, on_fire : Bool = false) : InterruptKind
        return InterruptKind::None unless bot.connected?
        return InterruptKind::None if bot.dead?

        dim = bot.world.name
        if dim.lchop("minecraft:") == "the_nether"
          return check_and_react_nether(bot, trace, on_fire)
        end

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

      private def self.check_and_react_nether(bot, trace : Telemetry::Trace?, on_fire : Bool) : InterruptKind
        loc = bot.location
        feet = loc.block
        health = bot.health.to_f64
        food = bot.food.to_i32

        feet_blk = bot.block_at(feet).try(&.name)
        head_blk = bot.block_at(feet.up).try(&.name)
        in_fire_or_lava = Nav::Hazards.lethal?(feet_blk) || Nav::Hazards.lethal?(head_blk)

        world = Nav::RosegoldWorldView.new(bot)
        feet_pos = Nav::BlockPos.new(feet.x, feet.y, feet.z)
        open_area = in_open?(world, feet_pos)

        fireball = nil
        fireball_closing = false
        ghast_in_open = false
        hoglin_or_brute_dist : Float64? = nil
        wither_skeleton = nil
        wither_skeleton_dist : Float64? = nil
        nearest_hostile = nil
        nearest_hostile_dist : Float64? = nil

        bot.entities.each do |ent|
          etype = ent.type
          next unless etype
          dist = (ent.position - loc).length

          if FIREBALL_ENTITIES.includes?(etype)
            if closing_projectile?(
                 loc.x, loc.y + 1.0, loc.z,
                 ent.position.x, ent.position.y, ent.position.z,
                 ent.velocity.x, ent.velocity.y, ent.velocity.z,
               )
              fireball_closing = true
              fireball = ent
            end
          elsif etype == "ghast" && dist <= 64.0 && open_area
            ghast_in_open = true
          elsif etype == "hoglin" || etype == "piglin_brute"
            if hoglin_or_brute_dist.nil? || dist < hoglin_or_brute_dist
              hoglin_or_brute_dist = dist
            end
          elsif etype == "wither_skeleton"
            if wither_skeleton_dist.nil? || dist < wither_skeleton_dist
              wither_skeleton_dist = dist
              wither_skeleton = ent
            end
          end

          if NETHER_HOSTILE_MOBS.includes?(etype)
            if nearest_hostile_dist.nil? || dist < nearest_hostile_dist
              nearest_hostile_dist = dist
              nearest_hostile = ent
            end
          end
        end

        inv = InventoryMgr.snapshot_inventory(bot)
        has_food = InventoryMgr.total_food_count(inv) > 0

        kind = evaluate_nether(
          dimension: bot.world.name,
          health: health,
          food: food,
          in_fire_or_lava: in_fire_or_lava,
          has_food: has_food,
          fireball_closing: fireball_closing,
          ghast_in_open: ghast_in_open,
          hoglin_or_brute_dist: hoglin_or_brute_dist,
          wither_skeleton_dist: wither_skeleton_dist,
          nearest_hostile_dist: nearest_hostile_dist,
          on_fire: on_fire,
        )

        return InterruptKind::None if kind == InterruptKind::None

        trace.try &.log("interrupt", {
          kind:                 kind.to_s,
          dimension:            bot.world.name,
          health:               health.round(2),
          food:                 food,
          in_fire_or_lava:      in_fire_or_lava,
          on_fire:              on_fire,
          fireball_closing:     fireball_closing,
          ghast_in_open:        ghast_in_open,
          hoglin_or_brute_dist: hoglin_or_brute_dist.try(&.round(2)),
          wither_skeleton_dist: wither_skeleton_dist.try(&.round(2)),
          nearest_hostile_dist: nearest_hostile_dist.try(&.round(2)),
          pos:                  {x: loc.x.round(2), y: loc.y.round(2), z: loc.z.round(2)},
        })

        case kind
        when InterruptKind::EscapeFireLava
          react_escape_fire_lava(bot)
        when InterruptKind::SidestepFireball
          react_sidestep_fireball(bot, fireball)
        when InterruptKind::GhastCover
          react_ghast_cover(bot)
        when InterruptKind::PillarThreat
          react_pillar_threat(bot)
        when InterruptKind::TunnelWitherSkeleton
          react_tunnel_wither_skeleton(bot, wither_skeleton)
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

      private def self.react_sidestep_fireball(bot, fireball) : Nil
        return unless fireball
        bot.stop_digging
        loc = bot.location
        sx, sz = sidestep_vector(loc.x, loc.z, fireball.position.x, fireball.position.z, 3.0)

        [{sx, sz}, {-sx, -sz}].each do |ox, oz|
          dest = Rosegold::Vec3d.new(loc.x + ox, loc.y, loc.z + oz)
          dest_blk = dest.block
          floor_blk = bot.block_at(dest_blk.down).try(&.name)
          feet_blk = bot.block_at(dest_blk).try(&.name)
          head_blk = bot.block_at(dest_blk.up).try(&.name)
          next unless floor_blk && feet_blk && head_blk
          next if Nav::Hazards.hazard?(floor_blk) || Nav::Hazards.hazard?(feet_blk) || Nav::Hazards.hazard?(head_blk)
          next if Nav::WorldView.non_solid_block?(floor_blk)
          next unless Nav::WorldView.non_solid_block?(feet_blk) && Nav::WorldView.non_solid_block?(head_blk)

          begin
            bot.sprint(true)
            bot.move_to(dest, stuck_timeout_ticks: 15)
          rescue Rosegold::Physics::MovementStuck
            # Try opposite side next
          ensure
            bot.sprint(false) if bot.connected?
          end
          return
        end
      end

      private def self.react_ghast_cover(bot) : Nil
        bot.stop_digging
        world = Nav::RosegoldWorldView.new(bot)
        feet = bot.location.block
        dug_in = false

        # Try to dig 3 blocks into an adjacent solid netherrack/stone wall and seal the entrance
        [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].each do |dx, dz|
          wall_pos = Nav::BlockPos.new(feet.x + dx, feet.y, feet.z + dz)
          wall_blk = world.block_name(wall_pos)
          next unless wall_blk && world.solid?(wall_pos) && Nav::Hazards.safe_to_dig?(world, wall_pos)

          steps_done = 0
          (1..3).each do |dist|
            break unless bot.connected? && !bot.dead?
            col = Nav::BlockPos.new(feet.x + dx * dist, feet.y, feet.z + dz * dist)
            head = col.plus(0, 1, 0)
            floor = col.plus(0, -1, 0)
            break unless world.solid?(floor) && !Nav::Hazards.hazard?(world.block_name(floor))
            break unless (world.passable?(col) || Nav::Hazards.safe_to_dig?(world, col)) &&
                         (world.passable?(head) || Nav::Hazards.safe_to_dig?(world, head))

            dig_cell(bot, col)
            dig_cell(bot, head)
            begin
              bot.move_to(Rosegold::Vec3d.new(col.x + 0.5, col.y.to_f64, col.z + 0.5), stuck_timeout_ticks: 20)
              steps_done += 1
            rescue Rosegold::Physics::MovementStuck
              break
            end
          end

          if steps_done >= 2
            seal_pos = Rosegold::Vec3i.new(feet.x + dx, feet.y, feet.z + dz)
            seal_head = Rosegold::Vec3i.new(feet.x + dx, feet.y + 1, feet.z + dz)
            if InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
              bot.place_block_against(seal_pos.down, BlockFace::Top)
              bot.wait_ticks(2) if bot.connected?
              bot.place_block_against(seal_pos, BlockFace::Top) if bot.block_at(seal_head).try { |b| Nav::WorldView.non_solid_block?(b.name) }
            end
            dug_in = true
            break
          end
        end

        unless dug_in
          # Fallback: move a short distance and cap overhead with cobblestone
          if InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
            [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].each do |dx, dz|
              pos = feet.plus(dx, 0, dz)
              bot.place_block_against(pos.down, BlockFace::Top) if bot.block_at(pos.down).try { |b| !Nav::WorldView.non_solid_block?(b.name) }
              bot.wait_ticks(2) if bot.connected?
            end
          end
        end

        # Wait until ghast leaves 64m range or 200 ticks elapse
        waited = 0
        while bot.connected? && !bot.dead? && waited < 200
          loc = bot.location
          ghast = bot.nearest_entity(max_distance: 64.0) { |e| e.type == "ghast" }
          break unless ghast
          bot.wait_ticks(10)
          waited += 10
        end
      end

      private def self.react_pillar_threat(bot) : Nil
        bot.stop_digging
        3.times do
          break unless bot.connected? && !bot.dead?
          break unless InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
          feet = bot.location.block
          above = feet.plus(0, 2, 0)
          break unless bot.block_at(above).try { |b| Nav::WorldView.non_solid_block?(b.name) }
          below = feet.down
          bot.look_at(Rosegold::Vec3d.new(feet.x + 0.5, feet.y.to_f64 - 0.1, feet.z + 0.5))
          bot.start_jump
          bot.wait_ticks(4) if bot.connected?
          bot.place_block_against(below, BlockFace::Top)
          bot.wait_ticks(4) if bot.connected?
          bot.stop_jump
        end
      end

      private def self.react_tunnel_wither_skeleton(bot, skeleton) : Nil
        bot.stop_digging
        world = Nav::RosegoldWorldView.new(bot)
        loc = bot.location
        feet = loc.block
        dx = skeleton ? (loc.x >= skeleton.position.x ? 1 : -1) : 1
        dz = 0
        if skeleton && (loc.z - skeleton.position.z).abs > (loc.x - skeleton.position.x).abs
          dx = 0
          dz = loc.z >= skeleton.position.z ? 1 : -1
        end

        (1..3).each do |dist|
          break unless bot.connected? && !bot.dead?
          col = Nav::BlockPos.new(feet.x + dx * dist, feet.y, feet.z + dz * dist)
          head = col.plus(0, 1, 0)
          floor = col.plus(0, -1, 0)
          break unless world.solid?(floor) && !Nav::Hazards.hazard?(world.block_name(floor))
          break unless (world.passable?(col) || Nav::Hazards.safe_to_dig?(world, col)) &&
                       (world.passable?(head) || Nav::Hazards.safe_to_dig?(world, head))
          dig_cell(bot, col)
          dig_cell(bot, head)
          begin
            bot.move_to(Rosegold::Vec3d.new(col.x + 0.5, col.y.to_f64, col.z + 0.5), stuck_timeout_ticks: 20)
          rescue Rosegold::Physics::MovementStuck
            break
          end
        end
      end

      private def self.dig_cell(bot, pos : Nav::BlockPos) : Nil
        vec = Rosegold::Vec3i.new(pos.x, pos.y, pos.z)
        blk = bot.block_at(vec)
        return unless blk && !Nav::WorldView.non_solid_block?(blk.name)
        InventoryMgr.equip_best_tool(bot, blk.name)
        bot.look_at(vec.centered_3d)
        est = begin
          bot.estimated_break_ticks(blk.name)
        rescue
          40
        end
        begin
          bot.start_digging
          (est + 15).times do
            break unless bot.connected?
            bot.wait_tick
            chk = bot.block_at(vec)
            break if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
          end
        ensure
          bot.stop_digging if bot.connected?
        end
        bot.wait_tick if bot.connected?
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
