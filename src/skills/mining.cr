require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "../brain/memory"
require "./inventory_mgr"
require "./safety"
require "./build"

module RosegoldDragon
  module Skills
    module Mining
      struct PeekResult
        getter safe : Bool
        getter hazard_pos : Nav::BlockPos?
        getter hazard_block : String?

        def initialize(@safe : Bool, @hazard_pos : Nav::BlockPos? = nil, @hazard_block : String? = nil)
        end
      end

      FACE_OFFSETS = [
        {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}, {0, 1, 0}, {0, -1, 0},
      ]

      CARDINAL_XZ = [{1, 0}, {0, 1}, {-1, 0}, {0, -1}]

      def self.ore_blocks(ore : String, dimension : String = "overworld") : Array(String)
        clean = ore.lchop("minecraft:").downcase
        dim = dimension.lchop("minecraft:")
        case clean
        when "iron"
          ["iron_ore", "deepslate_iron_ore"]
        when "coal"
          ["coal_ore", "deepslate_coal_ore"]
        when "gold"
          dim == "the_nether" ? ["nether_gold_ore"] : ["gold_ore", "deepslate_gold_ore"]
        when "diamond"
          ["diamond_ore", "deepslate_diamond_ore"]
        else
          ["#{clean}_ore"]
        end
      end

      def self.drop_item(ore : String, dimension : String = "overworld") : String
        clean = ore.lchop("minecraft:").downcase
        dim = dimension.lchop("minecraft:")
        case clean
        when "iron"    then "raw_iron"
        when "coal"    then "coal"
        when "gold"    then dim == "the_nether" ? "gold_nugget" : "raw_gold"
        when "diamond" then "diamond"
        else                clean
        end
      end

      def self.target_y(ore : String, current_y : Int32, dimension : String = "overworld") : Int32
        clean = ore.lchop("minecraft:").downcase
        dim = dimension.lchop("minecraft:")
        case clean
        when "iron"    then 16
        when "diamond" then -54
        when "gold"    then dim == "the_nether" ? 64 : -16
        when "coal"    then current_y >= 60 ? current_y : 96
        else                16
        end
      end

      def self.required_pickaxe_tier(ore : String) : Array(String)
        case ore.lchop("minecraft:").downcase
        when "coal"
          ["wooden_pickaxe", "stone_pickaxe", "iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        when "iron"
          ["stone_pickaxe", "iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        when "gold", "diamond"
          ["iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        else
          ["stone_pickaxe", "iron_pickaxe", "diamond_pickaxe", "netherite_pickaxe"]
        end
      end

      def self.has_required_pickaxe?(ore : String, inv : Hash(String, Int32)) : Bool
        required_pickaxe_tier(ore).any? { |pick| inv.fetch(pick, 0) > 0 }
      end

      def self.peek_dig(
        world : Nav::WorldView,
        target : Nav::BlockPos,
        check_water_above : Bool = true,
      ) : PeekResult
        blk = world.block_name(target)
        return PeekResult.new(false, target, blk) unless blk && Nav::Hazards.breakable?(blk)
        return PeekResult.new(false, target, "void") if Nav::Hazards.void?(world, target.y)

        FACE_OFFSETS.each do |dx, dy, dz|
          nb_pos = target.plus(dx, dy, dz)
          nb = world.block_name(nb_pos).try(&.lchop("minecraft:"))
          next unless nb
          if nb == "lava" || nb == "flowing_lava"
            return PeekResult.new(false, nb_pos, nb)
          end
        end

        if check_water_above
          above_pos = target.plus(0, 1, 0)
          above = world.block_name(above_pos).try(&.lchop("minecraft:"))
          if above == "water" || above == "flowing_water"
            return PeekResult.new(false, above_pos, above)
          end
        end

        PeekResult.new(true)
      end

      def self.staircase_step_safe?(
        world : Nav::WorldView,
        feet : Nav::BlockPos,
        dx : Int32,
        dz : Int32,
      ) : Bool
        # Never dig straight down.
        return false if dx == 0 && dz == 0

        next_col = feet.plus(dx, -1, dz)
        floor = next_col.plus(0, -1, 0)
        return false if Nav::Hazards.void?(world, floor.y)
        floor_blk = world.block_name(floor)
        return false unless floor_blk && world.solid?(floor) && !Nav::Hazards.hazard?(floor_blk)

        cells = [feet.plus(dx, 1, dz), feet.plus(dx, 0, dz), next_col]
        cells.all? do |cell|
          blk = world.block_name(cell)
          next false unless blk
          next false if Nav::Hazards.hazard?(blk)
          world.passable?(cell) || peek_dig(world, cell).safe
        end
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.mine_ore(
          bot,
          ore : String,
          count : Int32,
          trace : Telemetry::Trace? = nil,
          memory : Brain::Memory? = nil,
          max_time_s : Int32 = 180,
          seal_entrance : Bool = false,
          stay_underground : Bool = false,
        ) : ToolExecution
          clean_ore = ore.lchop("minecraft:").downcase
          dim = bot.world.name
          inv_start = InventoryMgr.snapshot_inventory(bot)
          unless has_required_pickaxe?(clean_ore, inv_start)
            return ToolExecution.new(false, "Missing required pickaxe tier for #{clean_ore} ore", {
              "ore" => JSON::Any.new(clean_ore),
            })
          end

          blocks = ore_blocks(clean_ore, dim)
          item_key = drop_item(clean_ore, dim)
          inv_before = bot.inventory.count(item_key)
          target_total = inv_before + count
          entry_vec = bot.location.block
          entry_pos = Nav::BlockPos.new(entry_vec.x, entry_vec.y, entry_vec.z)
          goal_y = target_y(clean_ore, entry_pos.y, dim)
          deadline = Time.instant + max_time_s.seconds
          world = Nav::RosegoldWorldView.new(bot)

          blocks_dug = 0
          torches_placed = 0
          lava_plugged = 0
          dir_idx = 0
          tunnel_steps = 0
          staircase_steps = 0
          entrance_sealed = false

          while bot.connected? && !bot.dead? && bot.inventory.count(item_key) < target_total && Time.instant < deadline
            Safety.check_and_react(bot, trace)
            break unless bot.connected? && !bot.dead?

            record_nearby_lava(bot, memory)

            # 1. Always mine visible ore first.
            visible = find_ores(bot, blocks, radius: 24)
            unless visible.empty?
              target_snap = visible.first
              if mine_ore_block(bot, world, target_snap.position, target_snap.name, item_key, target_total, trace)
                blocks_dug += 1
                torches_placed += maybe_place_torch(bot, blocks_dug)
                next
              else
                lava_plugged += 1 if try_plug_adjacent_hazard(bot, world, target_snap.position)
              end
            end

            # 2. Dig 1x2 staircase toward the ore's best Y.
            feet_vec = bot.location.block
            feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
            dx, dz = CARDINAL_XZ[dir_idx % 4]

            if feet.y > goal_y + 2 && dim.lchop("minecraft:") == "overworld"
              if staircase_step_safe?(world, feet, dx, dz)
                cells = [feet.plus(dx, 1, dz), feet.plus(dx, 0, dz), feet.plus(dx, -1, dz)]
                dug_ok = true
                cells.each do |c|
                  next if world.passable?(c)
                  peek = peek_dig(world, c)
                  unless peek.safe
                    lava_plugged += 1 if plug_hazard(bot, peek)
                    dir_idx += 1
                    dug_ok = false
                    break
                  end
                  if mine_single_confirmed(bot, c)
                    blocks_dug += 1
                    torches_placed += maybe_place_torch(bot, blocks_dug)
                  else
                    dug_ok = false
                    break
                  end
                end
                if dug_ok
                  step_dest = feet.plus(dx, -1, dz)
                  begin
                    bot.move_to(Rosegold::Vec3d.new(step_dest.x + 0.5, step_dest.y.to_f64, step_dest.z + 0.5), stuck_timeout_ticks: 25)
                    staircase_steps += 1
                    if seal_entrance && !entrance_sealed && staircase_steps == 2
                      Build.seal_staircase_behind(bot, step_dest, dx, dz)
                      entrance_sealed = true
                    end
                  rescue Rosegold::Physics::MovementStuck
                    dir_idx += 1
                  end
                end
                next
              else
                dir_idx += 1
              end
            end

            # 3. 1x2 branch tunnel with side checks every 3 blocks.
            next_col = feet.plus(dx, 0, dz)
            head = next_col.plus(0, 1, 0)
            floor = next_col.plus(0, -1, 0)

            unless world.solid?(floor) && !Nav::Hazards.hazard?(world.block_name(floor))
              dir_idx += 1
              next
            end

            peek_feet = peek_dig(world, next_col)
            peek_head = peek_dig(world, head)
            if (!world.passable?(next_col) && !peek_feet.safe) || (!world.passable?(head) && !peek_head.safe)
              lava_plugged += 1 if plug_hazard(bot, peek_feet.safe ? peek_head : peek_feet)
              dir_idx += 1
              next
            end

            dug_step = true
            [next_col, head].each do |c|
              next if world.passable?(c)
              if mine_single_confirmed(bot, c)
                blocks_dug += 1
                torches_placed += maybe_place_torch(bot, blocks_dug)
              else
                dug_step = false
                break
              end
            end
            break unless dug_step

            begin
              bot.move_to(Rosegold::Vec3d.new(next_col.x + 0.5, next_col.y.to_f64, next_col.z + 0.5), stuck_timeout_ticks: 25)
            rescue Rosegold::Physics::MovementStuck
              dir_idx += 1
              next
            end

            tunnel_steps += 1
            if tunnel_steps % 3 == 0
              # Side check for adjacent ore blocks in the wall.
              side_ores = find_ores(bot, blocks, radius: 5)
              side_ores.each do |snap|
                break if bot.inventory.count(item_key) >= target_total || Time.instant >= deadline
                if mine_ore_block(bot, world, snap.position, snap.name, item_key, target_total, trace)
                  blocks_dug += 1
                end
              end
            end
          end

          # Return toward entry column unless asked to stay underground during overworld night.
          returned = false
          if bot.connected? && !bot.dead? && !stay_underground
            opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: true, max_nodes: 2500, goal_tolerance: 2)
            returned = Nav::Executor.navigate_to(bot, entry_pos, trace, opts)
          end

          inv_after = bot.inventory.count(item_key)
          collected = inv_after - inv_before
          ok = collected >= count

          details = {
            "ore"               => JSON::Any.new(clean_ore),
            "item"              => JSON::Any.new(item_key),
            "requested"         => JSON::Any.new(count.to_i64),
            "collected"         => JSON::Any.new(collected.to_i64),
            "inventory_after"   => JSON::Any.new(inv_after.to_i64),
            "blocks_dug"        => JSON::Any.new(blocks_dug.to_i64),
            "torches_placed"    => JSON::Any.new(torches_placed.to_i64),
            "lava_plugged"      => JSON::Any.new(lava_plugged.to_i64),
            "returned_to_entry" => JSON::Any.new(returned),
          }
          summary = "Mined #{collected}/#{count} #{item_key} (blocks_dug=#{blocks_dug}, lava_plugged=#{lava_plugged}, returned=#{returned})"
          ToolExecution.new(ok, summary, details)
        end

        private def self.find_ores(bot, names : Array(String), radius : Int32) : Array(Rosegold::Bot::BlockSnapshot)
          results = [] of Rosegold::Bot::BlockSnapshot
          names.each do |bname|
            bot.find_blocks(bname, radius: radius, limit: 12).each do |snap|
              results << snap
            end
          end
          loc = bot.location
          results.sort_by! do |snap|
            dx = (snap.position.x + 0.5) - loc.x
            dy = (snap.position.y + 0.5) - loc.y
            dz = (snap.position.z + 0.5) - loc.z
            dx * dx + dy * dy + dz * dz
          end
          results
        end

        private def self.mine_ore_block(
          bot,
          world : Nav::WorldView,
          target : Rosegold::Vec3i,
          expected_name : String,
          item_key : String,
          target_total : Int32,
          trace : Telemetry::Trace?,
        ) : Bool
          pos = Nav::BlockPos.new(target.x, target.y, target.z)
          return false unless peek_dig(world, pos).safe

          if (target.centered_3d - bot.eyes).length > 4.2
            opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: false, allow_pillar: false, max_nodes: 2000, goal_tolerance: 2)
            Nav::Executor.navigate_to(bot, pos, trace, opts)
          end
          return false if (target.centered_3d - bot.eyes).length > 4.5

          InventoryMgr.equip_best_tool(bot, expected_name)
          return false unless mine_single_confirmed(bot, pos)

          collect_drops_near(bot, target, item_key, target_total)
          true
        end

        private def self.mine_single_confirmed(bot, pos : Nav::BlockPos) : Bool
          vec = Rosegold::Vec3i.new(pos.x, pos.y, pos.z)
          blk = bot.block_at(vec)
          return true if blk.nil? || Nav::WorldView.non_solid_block?(blk.name)

          InventoryMgr.equip_best_tool(bot, blk.name)
          bot.look_at(vec.centered_3d)
          est = begin
            bot.estimated_break_ticks(blk.name)
          rescue
            80
          end
          broken = false
          begin
            bot.start_digging
            (est + 25).times do
              break unless bot.connected?
              bot.wait_tick
              chk = bot.block_at(vec)
              if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
                broken = true
                break
              end
            end
          ensure
            bot.stop_digging if bot.connected?
          end
          bot.wait_tick if bot.connected?
          broken
        end

        private def self.collect_drops_near(bot, target : Rosegold::Vec3i, item_key : String, target_total : Int32) : Nil
          12.times do
            break unless bot.connected?
            break if bot.inventory.count(item_key) >= target_total
            if item_ent = bot.nearest_entity(max_distance: 5.0) { |e| e.type == "item" }
              begin
                bot.move_to(item_ent.position.with_y(bot.location.y), stuck_timeout_ticks: 15)
              rescue Rosegold::Physics::MovementStuck
                bot.wait_tick
              end
            else
              bot.wait_tick
            end
          end
        end

        private def self.maybe_place_torch(bot, blocks_dug : Int32) : Int32
          return 0 unless blocks_dug > 0 && blocks_dug % 8 == 0
          return 0 if bot.inventory.count("torch") <= 0
          return 0 unless bot.inventory.pick("torch")

          feet = bot.location.block
          below = feet.down
          return 0 unless bot.block_at(below).try { |b| !Nav::WorldView.non_solid_block?(b.name) }
          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.place_block_against(below, BlockFace::Top)
          bot.wait_ticks(2) if bot.connected?
          chk = bot.block_at(feet).try(&.name.lchop("minecraft:"))
          (chk == "torch" || chk == "wall_torch") ? 1 : 0
        end

        private def self.plug_hazard(bot, peek : PeekResult) : Bool
          return false unless hpos = peek.hazard_pos
          return false unless InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
          if support = Nav::Executor.find_placement_support(bot, hpos)
            against, face = support
            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.place_block_against(against, face)
            bot.wait_ticks(2) if bot.connected?
            return true
          end
          false
        end

        private def self.try_plug_adjacent_hazard(bot, world : Nav::WorldView, target : Rosegold::Vec3i) : Bool
          pos = Nav::BlockPos.new(target.x, target.y, target.z)
          peek = peek_dig(world, pos)
          return false if peek.safe
          plug_hazard(bot, peek)
        end

        private def self.record_nearby_lava(bot, memory : Brain::Memory?) : Nil
          return unless memory
          return if memory.has?("lava_pool")
          hits = bot.find_blocks("lava", radius: 24, limit: 8)
          hits.each do |snap|
            if snap.properties["level"]? == "0"
              memory.set("lava_pool", bot.world.name, snap.position.x, snap.position.y, snap.position.z)
              return
            end
          end
        end
      {% end %}
    end
  end
end
