require "../tool_execution"
require "../nav/world_view"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "./inventory_mgr"
require "./safety"

module RosegoldDragon
  module Skills
    module Craft
      RECIPES_2X2 = Set{
        "oak_planks",
        "spruce_planks",
        "birch_planks",
        "acacia_planks",
        "dark_oak_planks",
        "jungle_planks",
        "cherry_planks",
        "mangrove_planks",
        "stick",
        "crafting_table",
        "torch",
        "flint_and_steel",
      }

      def self.run(
        bot,
        item_name : String,
        count : Int32 = 1,
        trace : Telemetry::Trace? = nil,
        pickup_station : Bool = false,
      ) : ToolExecution
        Safety.check_and_react(bot, trace)
        inv = InventoryMgr.snapshot_inventory(bot)
        resolved = resolve_item_name(item_name.lchop("minecraft:"), inv)

        if duplicate_station_held?(resolved, inv)
          have = inv.fetch(resolved, 0) + inv.fetch("minecraft:#{resolved}", 0)
          return ToolExecution.new(
            true,
            "Already have #{have}x #{resolved} in inventory; skipped duplicate craft",
            {
              "item"            => JSON::Any.new(resolved),
              "requested"       => JSON::Any.new(count.to_i64),
              "crafted"         => JSON::Any.new(0_i64),
              "inventory_after" => JSON::Any.new(have.to_i64),
              "placed_table"    => JSON::Any.new(false),
              "skipped_dup"     => JSON::Any.new(true),
            },
          )
        end

        # Auto-craft missing intermediate planks and sticks in 2x2 inventory
        ensure_intermediates(bot, resolved, count)

        pre_inv = InventoryMgr.snapshot_inventory(bot)
        pre_missing = missing_ingredients(resolved, count, pre_inv)
        unless pre_missing.empty?
          return ToolExecution.new(
            false,
            format_missing_summary(resolved, pre_missing),
            {
              "item"            => JSON::Any.new(resolved),
              "requested"       => JSON::Any.new(count.to_i64),
              "crafted"         => JSON::Any.new(0_i64),
              "inventory_after" => JSON::Any.new(pre_inv.fetch(resolved, 0).to_i64),
              "placed_table"    => JSON::Any.new(false),
            },
          )
        end

        needed_cobble = required_ingredients(resolved, count, pre_inv).fetch("cobblestone", 0)

        {% if @top_level.has_constant?("Rosegold") %}
          table_pos : Rosegold::Vec3i? = nil
        {% else %}
          table_pos = nil
        {% end %}
        placed_table = false

        if requires_table?(resolved)
          # Auto-craft a crafting_table if we neither see one nearby nor hold one
          if bot.find_block("crafting_table", radius: 16).nil? && bot.inventory.count("crafting_table") == 0
            ensure_intermediates(bot, "crafting_table", 1)
            craft_single(bot, "crafting_table", 1, nil)
          end

          table_pos, placed_table = find_or_place_station(bot, "crafting_table", trace)
          if table_pos && !navigate_near(bot, table_pos, trace, reserve_cobblestone: needed_cobble)
            # Existing table is unreachable (e.g. up on the surface while underground);
            # craft and place a fresh crafting_table right beside the bot.
            if bot.inventory.count("crafting_table") == 0
              ensure_intermediates(bot, "crafting_table", 1)
              craft_single(bot, "crafting_table", 1, nil)
            end
            local_pos = place_station_nearby(bot, "crafting_table")
            if local_pos
              table_pos = local_pos
              placed_table = true
            end
          end

          unless table_pos
            return ToolExecution.new(
              false,
              "Cannot craft #{resolved}: no crafting_table nearby or placeable from inventory",
              {"item" => JSON::Any.new(resolved)},
            )
          end
        end

        inv_before_craft = InventoryMgr.snapshot_inventory(bot)
        missing_before_craft = missing_ingredients(resolved, count, inv_before_craft)
        unless missing_before_craft.empty?
          return ToolExecution.new(
            false,
            format_missing_summary(resolved, missing_before_craft),
            {
              "item"            => JSON::Any.new(resolved),
              "requested"       => JSON::Any.new(count.to_i64),
              "crafted"         => JSON::Any.new(0_i64),
              "inventory_after" => JSON::Any.new(inv_before_craft.fetch(resolved, 0).to_i64),
              "placed_table"    => JSON::Any.new(placed_table),
            },
          )
        end

        before_count = bot.inventory.count(resolved)
        placements = placements_for(resolved, count)
        crafted_ok = craft_single(bot, resolved, placements, table_pos)

        # If table crafting failed (e.g. ceiling/wall blocked line-of-sight to existing table),
        # place a fresh crafting_table directly beside the bot and retry once if ingredients are present.
        if !crafted_ok && requires_table?(resolved) && bot.inventory.count(resolved) == before_count
          retry_missing = missing_ingredients(resolved, count, InventoryMgr.snapshot_inventory(bot))
          if retry_missing.empty?
            if bot.inventory.count("crafting_table") == 0
              ensure_intermediates(bot, "crafting_table", 1)
              craft_single(bot, "crafting_table", 1, nil)
            end
            if local_pos = place_station_nearby(bot, "crafting_table", allow_clear: true)
              table_pos = local_pos
              placed_table = true
              crafted_ok = craft_single(bot, resolved, placements, table_pos)
            end
          end
        end

        after_count = bot.inventory.count(resolved)
        delta = Math.max(0, after_count - before_count)
        died = bot.dead?

        ok = !died && (crafted_ok || delta > 0)
        details = {
          "item"            => JSON::Any.new(resolved),
          "requested"       => JSON::Any.new(count.to_i64),
          "crafted"         => JSON::Any.new(delta.to_i64),
          "inventory_after" => JSON::Any.new(after_count.to_i64),
          "placed_table"    => JSON::Any.new(placed_table),
          "died"            => JSON::Any.new(died),
        }
        if tp = table_pos
          details["table_pos"] = JSON::Any.new({
            "x" => JSON::Any.new(tp.x.to_i64),
            "y" => JSON::Any.new(tp.y.to_i64),
            "z" => JSON::Any.new(tp.z.to_i64),
          })
          {% if @top_level.has_constant?("Rosegold") %}
            if pickup_station && placed_table && !died
              picked_up = pickup_station_block(bot, tp, "crafting_table")
              details["picked_up_table"] = JSON::Any.new(picked_up)
            end
          {% end %}
        end

        summary = if died
                    "Failed to craft #{resolved}: died during call (total=#{after_count})"
                  elsif ok
                    "Crafted #{delta}x #{resolved} (total=#{after_count})"
                  else
                    missing_after = missing_ingredients(resolved, count, InventoryMgr.snapshot_inventory(bot))
                    if !missing_after.empty?
                      format_missing_summary(resolved, missing_after)
                    else
                      "Failed to craft #{resolved} (total=#{after_count}, recipe or table interaction failed)"
                    end
                  end
        ToolExecution.new(ok, summary, details)
      end

      def self.resolve_item_name(clean : String, inv : Hash(String, Int32)) : String
        return "stick" if clean == "sticks"
        return clean unless clean == "planks" || clean == "any_planks"
        if log = InventoryMgr.any_log_in(inv)
          return InventoryMgr.log_to_planks(log)
        end
        if plank = InventoryMgr.any_plank_in(inv)
          return plank
        end
        "oak_planks"
      end

      def self.duplicate_station_held?(item : String, inv : Hash(String, Int32)) : Bool
        clean = item.lchop("minecraft:")
        return false unless clean == "crafting_table" || clean == "furnace"
        (inv.fetch(clean, 0) + inv.fetch("minecraft:#{clean}", 0)) > 0
      end

      def self.requires_table?(item : String) : Bool
        !RECIPES_2X2.includes?(item)
      end

      def self.required_ingredients(item : String, count : Int32, inv : Hash(String, Int32)) : Hash(String, Int32)
        resolved = resolve_item_name(item.lchop("minecraft:"), inv)
        pattern = pattern_for(resolved, inv)
        return {} of String => Int32 unless pattern

        batches = placements_for(resolved, count)
        req = Hash(String, Int32).new(0)
        pattern.each do |row|
          row.each do |cell|
            next unless cell
            req[cell] += batches
          end
        end
        req
      end

      def self.logs_needed_for(
        item : String,
        count : Int32,
        inv : Hash(String, Int32),
        needs_table_wood : Bool = false,
      ) : Int32
        norm_inv = Hash(String, Int32).new(0)
        inv.each do |k, v|
          norm_inv[k.lchop("minecraft:")] += v if v > 0
        end

        resolved = resolve_item_name(item.lchop("minecraft:"), norm_inv)
        req = required_ingredients(resolved, count, norm_inv)
        req_sticks = req.fetch("stick", 0)
        req_planks = req.sum { |k, v| k.ends_with?("_planks") ? v : 0 }
        req_planks += 4 if needs_table_wood && requires_table?(resolved)
        req_logs = req.sum { |k, v| k.ends_with?("_log") ? v : 0 }

        missing_sticks = Math.max(0, req_sticks - norm_inv.fetch("stick", 0))
        planks_for_sticks = missing_sticks > 0 ? ((missing_sticks + 3) // 4) * 2 : 0
        missing_planks = Math.max(0, req_planks + planks_for_sticks - InventoryMgr.total_planks(norm_inv))
        logs_for_planks = missing_planks > 0 ? (missing_planks + 3) // 4 : 0
        Math.max(0, req_logs + logs_for_planks - InventoryMgr.total_logs(norm_inv))
      end

      def self.missing_ingredients(item : String, count : Int32, inv : Hash(String, Int32)) : Hash(String, {Int32, Int32})
        resolved = resolve_item_name(item.lchop("minecraft:"), inv)
        missing = {} of String => {Int32, Int32}
        required_ingredients(resolved, count, inv).each do |ing, need|
          have = inv.fetch(ing, 0)
          if have < need && ing.ends_with?("_planks")
            if alt = InventoryMgr.best_plank_in(inv)
              alt_have = inv.fetch(alt, 0)
              have = alt_have if alt_have > have
            end
            total_have = InventoryMgr.total_planks(inv)
            have = total_have if total_have > have
          end
          missing[ing] = {have, need} if have < need
        end
        missing
      end

      def self.format_missing_summary(item : String, missing : Hash(String, {Int32, Int32})) : String
        parts = missing.keys.sort.map do |ing|
          have, need = missing[ing]
          "#{ing} (have #{have}, need #{need})"
        end
        "Cannot craft #{item}: missing #{parts.join(", ")}"
      end

      private def self.placements_for(item : String, desired_count : Int32) : Int32
        per_craft = if item.ends_with?("_planks") || item == "stick" || item == "torch"
                      4
                    else
                      1
                    end
        Math.max(1, (desired_count + per_craft - 1) // per_craft)
      end

      private def self.ensure_intermediates(bot, target : String, count : Int32) : Nil
        inv = InventoryMgr.snapshot_inventory(bot)
        req = required_ingredients(target, count, inv)
        needed_planks = req.sum { |k, v| k.ends_with?("_planks") ? v : 0 }
        needed_sticks = req.fetch("stick", 0)

        # Sticks themselves need planks if we do not have enough sticks.
        missing_sticks = Math.max(0, needed_sticks - inv.fetch("stick", 0))
        if missing_sticks > 0
          stick_batches = (missing_sticks + 3) // 4
          needed_planks += stick_batches * 2
        end

        # Craft missing planks from available logs in 2x2 inventory.
        if needed_planks > 0
          inv = InventoryMgr.snapshot_inventory(bot)
          have_planks = InventoryMgr.total_planks(inv)
          best_plank = InventoryMgr.best_plank_in(inv)
          best_plank_count = best_plank ? inv.fetch(best_plank, 0) : 0
          if have_planks < needed_planks || best_plank_count < needed_planks
            deficit = Math.max(needed_planks - have_planks, needed_planks - best_plank_count)
            batches_needed = (deficit + 3) // 4
            preferred_log = best_plank ? InventoryMgr.planks_to_log(best_plank) : nil
            ordered_logs = InventoryMgr::WOOD_LOGS.sort_by do |log_name|
              {log_name == preferred_log ? 0 : 1, -bot.inventory.count(log_name), log_name}
            end
            ordered_logs.each do |log_name|
              break if batches_needed <= 0
              avail = bot.inventory.count(log_name)
              next if avail <= 0
              use_logs = Math.min(avail, batches_needed)
              plank_name = InventoryMgr.log_to_planks(log_name)
              craft_single(bot, plank_name, use_logs, nil)
              batches_needed -= use_logs
            end
          end
        end

        # Craft missing sticks from available planks in 2x2 inventory.
        if needed_sticks > 0
          have_sticks = bot.inventory.count("stick")
          if have_sticks < needed_sticks
            batches = (needed_sticks - have_sticks + 3) // 4
            craft_single(bot, "stick", batches, nil)
          end
        end
      end

      {% if @top_level.has_constant?("Rosegold") %}
        private def self.craft_single(bot, item : String, placements : Int32, table : Rosegold::Vec3i?) : Bool
          before = bot.inventory.count(item)

          # 1. Try recipe book via Rosegold::Bot#craft
          begin
            bot.craft(item, placements, table: table)
            bot.wait_ticks(2) if bot.connected?
            return true if bot.inventory.count(item) > before
          rescue Rosegold::Bot::CraftingError
            # Fall back to manual pattern crafting
          rescue
            # Fall back to manual pattern crafting
          end

          # 2. Fallback: explicit craft_pattern only when all ingredients are present
          inv = InventoryMgr.snapshot_inventory(bot)
          per_craft = (item.ends_with?("_planks") || item == "stick" || item == "torch") ? 4 : 1
          return false unless missing_ingredients(item, placements * per_craft, inv).empty?
          pattern = pattern_for(item, inv)
          return false unless pattern

          begin
            bot.craft_pattern(pattern, placements, table: table)
            bot.wait_ticks(2) if bot.connected?
            bot.inventory.count(item) > before
          rescue
            bot.wait_ticks(5) if bot.connected?
            false
          end
        end
      {% else %}
        private def self.craft_single(bot, item : String, placements : Int32, table) : Bool
          false
        end
      {% end %}

      private def self.pick_planks(inv : Hash(String, Int32), needed : Int32) : Array(String)
        if best = InventoryMgr.best_plank_in(inv)
          return Array.new(needed, best) if inv.fetch(best, 0) >= needed
        end

        picked = [] of String
        InventoryMgr::WOOD_PLANKS.each do |p|
          avail = inv.fetch(p, 0)
          next if avail <= 0
          take = Math.min(avail, needed - picked.size)
          take.times { picked << p }
          break if picked.size >= needed
        end

        fallback = InventoryMgr.best_plank_in(inv) || "oak_planks"
        while picked.size < needed
          picked << fallback
        end
        picked
      end

      def self.pattern_for(item : String, inv : Hash(String, Int32)) : Array(Array(String?))?
        resolved = resolve_item_name(item.lchop("minecraft:"), inv)
        plank = InventoryMgr.best_plank_in(inv) || "oak_planks"

        if resolved.ends_with?("_planks")
          log = InventoryMgr.planks_to_log(resolved)
          return [[log.as(String?)]]
        end

        raw_pattern = case resolved
                      when "stick"
                        [[plank.as(String?)], [plank.as(String?)]]
                      when "crafting_table"
                        [
                          [plank.as(String?), plank.as(String?)],
                          [plank.as(String?), plank.as(String?)],
                        ]
                      when "wooden_pickaxe"
                        [
                          [plank.as(String?), plank.as(String?), plank.as(String?)],
                          [nil, "stick".as(String?), nil],
                          [nil, "stick".as(String?), nil],
                        ]
                      when "wooden_sword"
                        [
                          [plank.as(String?)],
                          [plank.as(String?)],
                          ["stick".as(String?)],
                        ]
                      when "wooden_axe"
                        [
                          [plank.as(String?), plank.as(String?), nil],
                          [plank.as(String?), "stick".as(String?), nil],
                          [nil, "stick".as(String?), nil],
                        ]
                      when "wooden_shovel"
                        [
                          [plank.as(String?)],
                          ["stick".as(String?)],
                          ["stick".as(String?)],
                        ]
                      when "stone_pickaxe"
                        [
                          ["cobblestone".as(String?), "cobblestone".as(String?), "cobblestone".as(String?)],
                          [nil, "stick".as(String?), nil],
                          [nil, "stick".as(String?), nil],
                        ]
                      when "stone_sword"
                        [
                          ["cobblestone".as(String?)],
                          ["cobblestone".as(String?)],
                          ["stick".as(String?)],
                        ]
                      when "stone_axe"
                        [
                          ["cobblestone".as(String?), "cobblestone".as(String?), nil],
                          ["cobblestone".as(String?), "stick".as(String?), nil],
                          [nil, "stick".as(String?), nil],
                        ]
                      when "stone_shovel"
                        [
                          ["cobblestone".as(String?)],
                          ["stick".as(String?)],
                          ["stick".as(String?)],
                        ]
                      when "iron_pickaxe"
                        [
                          ["iron_ingot".as(String?), "iron_ingot".as(String?), "iron_ingot".as(String?)],
                          [nil, "stick".as(String?), nil],
                          [nil, "stick".as(String?), nil],
                        ]
                      when "iron_sword"
                        [
                          ["iron_ingot".as(String?)],
                          ["iron_ingot".as(String?)],
                          ["stick".as(String?)],
                        ]
                      when "furnace"
                        [
                          ["cobblestone".as(String?), "cobblestone".as(String?), "cobblestone".as(String?)],
                          ["cobblestone".as(String?), nil, "cobblestone".as(String?)],
                          ["cobblestone".as(String?), "cobblestone".as(String?), "cobblestone".as(String?)],
                        ]
                      when "chest"
                        [
                          [plank.as(String?), plank.as(String?), plank.as(String?)],
                          [plank.as(String?), nil, plank.as(String?)],
                          [plank.as(String?), plank.as(String?), plank.as(String?)],
                        ]
                      when "torch"
                        fuel = inv.fetch("coal", 0) > 0 ? "coal" : "charcoal"
                        [[fuel.as(String?)], ["stick".as(String?)]]
                      when "bucket"
                        [
                          ["iron_ingot".as(String?), nil, "iron_ingot".as(String?)],
                          [nil, "iron_ingot".as(String?), nil],
                        ]
                      when "flint_and_steel"
                        [
                          ["iron_ingot".as(String?), "flint".as(String?)],
                        ]
                      when "shield"
                        [
                          [plank.as(String?), "iron_ingot".as(String?), plank.as(String?)],
                          [plank.as(String?), plank.as(String?), plank.as(String?)],
                          [nil, plank.as(String?), nil],
                        ]
                      else
                        nil
                      end
        return nil unless raw_pattern

        plank_slots = raw_pattern.sum { |row| row.count { |cell| cell && cell.ends_with?("_planks") } }
        return raw_pattern if plank_slots == 0 || inv.fetch(plank, 0) >= plank_slots

        chosen = pick_planks(inv, plank_slots)
        idx = 0
        raw_pattern.map do |row|
          row.map do |cell|
            if cell && cell.ends_with?("_planks")
              replacement = chosen[idx]
              idx += 1
              replacement.as(String?)
            else
              cell
            end
          end
        end
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.find_or_place_station(bot, block_name : String, trace : Telemetry::Trace?) : {Rosegold::Vec3i?, Bool}
          if existing = bot.find_block(block_name, radius: 16)
            return {existing.position, false}
          end

          if placed = place_station_nearby(bot, block_name, allow_clear: true)
            return {placed, true}
          end

          {nil, false}
        end

        def self.place_station_nearby(bot, block_name : String, allow_clear : Bool = false) : Rosegold::Vec3i?
          return nil if bot.inventory.count(block_name) <= 0
          return nil unless bot.inventory.pick(block_name)

          feet = bot.location.block
          offsets = [
            {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
            {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
            {1, -1, 0}, {-1, -1, 0}, {0, -1, 1}, {0, -1, -1},
            {1, 0, 1}, {-1, 0, 1}, {1, 0, -1}, {-1, 0, -1},
            {2, 0, 0}, {-2, 0, 0}, {0, 0, 2}, {0, 0, -2},
            {2, 1, 0}, {-2, 1, 0}, {0, 1, 2}, {0, 1, -2},
            {2, -1, 0}, {-2, -1, 0}, {0, -1, 2}, {0, -1, -2},
          ]

          offsets.each do |dx, dy, dz|
            place_pos = feet.plus(dx, dy, dz)
            floor_pos = place_pos.down
            cur = bot.block_at(place_pos)
            flr = bot.block_at(floor_pos)
            next unless cur && Nav::WorldView.non_solid_block?(cur.name)
            next unless flr && !Nav::WorldView.non_solid_block?(flr.name)

            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.inventory.pick(block_name)
            bot.place_block_against(floor_pos, BlockFace::Top)
            bot.wait_ticks(4) if bot.connected?

            if bot.block_at(place_pos).try(&.name) == block_name
              return place_pos
            end
          end

          if allow_clear
            [{1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}].each do |dx, dy, dz|
              place_pos = feet.plus(dx, dy, dz)
              floor_pos = place_pos.down
              cur = bot.block_at(place_pos)
              flr = bot.block_at(floor_pos)
              next unless cur && Nav::Hazards.breakable?(cur.name) && !Nav::Hazards.hazard?(cur.name)
              next unless flr && !Nav::WorldView.non_solid_block?(flr.name)

              InventoryMgr.equip_best_tool(bot, cur.name)
              bot.look_at(place_pos.centered_3d)
              est = begin
                bot.estimated_break_ticks(cur.name)
              rescue
                40
              end
              begin
                bot.start_digging
                (est + 15).times do
                  break unless bot.connected?
                  bot.wait_tick
                  chk = bot.block_at(place_pos)
                  break if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
                end
              ensure
                bot.stop_digging if bot.connected?
              end
              bot.wait_tick if bot.connected?

              bot.inventory.pick(block_name)
              bot.place_block_against(floor_pos, BlockFace::Top)
              bot.wait_ticks(4) if bot.connected?

              if bot.block_at(place_pos).try(&.name) == block_name
                return place_pos
              end
            end
          end

          # Last resort: jump-place directly under the bot's own feet (works on any solid ground/leaves)
          if bot.inventory.count(block_name) > 0 && bot.inventory.pick(block_name)
            feet_now = bot.location.block
            below = feet_now.down
            above_head = feet_now.plus(0, 2, 0)
            if bot.block_at(below).try { |b| !Nav::WorldView.non_solid_block?(b.name) } &&
               bot.block_at(above_head).try { |b| Nav::WorldView.non_solid_block?(b.name) }
              bot.stop_digging
              bot.start_jump
              bot.wait_ticks(4) if bot.connected?
              bot.inventory.pick(block_name)
              bot.place_block_against(below, BlockFace::Top)
              bot.wait_ticks(3) if bot.connected?
              bot.stop_jump
              bot.wait_ticks(3) if bot.connected?
              if bot.block_at(feet_now).try(&.name) == block_name
                return feet_now
              end
            end
          end

          nil
        end

        def self.pickup_station_block(bot, pos : Rosegold::Vec3i, block_name : String) : Bool
          return false unless bot.connected? && !bot.dead?
          return false unless (pos.centered_3d - bot.eyes).length <= 4.3
          cur = bot.block_at(pos)
          return false unless cur && cur.name.lchop("minecraft:") == block_name

          before = bot.inventory.count(block_name)
          InventoryMgr.equip_best_tool(bot, block_name)
          bot.look_at(pos.centered_3d)
          est = begin
            bot.estimated_break_ticks(block_name)
          rescue
            60
          end
          broken = false
          begin
            bot.start_digging
            (est + 20).times do
              break unless bot.connected? && !bot.dead?
              bot.wait_tick
              chk = bot.block_at(pos)
              if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
                broken = true
                break
              end
            end
          ensure
            bot.stop_digging if bot.connected?
          end
          return false unless broken

          15.times do
            break unless bot.connected? && !bot.dead?
            return true if bot.inventory.count(block_name) > before
            if item_ent = bot.nearest_entity(max_distance: 4.5) { |e| e.type == "item" }
              begin
                bot.move_to(item_ent.position.with_y(bot.location.y), stuck_timeout_ticks: 12)
              rescue Rosegold::Physics::MovementStuck
                bot.wait_tick
              end
            else
              begin
                bot.move_to(pos.centered_floor.with_y(bot.location.y), stuck_timeout_ticks: 10)
              rescue Rosegold::Physics::MovementStuck
                bot.wait_tick
              end
            end
          end
          bot.inventory.count(block_name) > before
        end

        def self.navigate_near(
          bot,
          target : Rosegold::Vec3i,
          trace : Telemetry::Trace?,
          reserve_cobblestone : Int32 = 0,
        ) : Bool
          dy = (target.y - bot.location.y.floor).abs
          return true if (target.centered_3d - bot.eyes).length <= 3.8 && dy <= 2

          inv = InventoryMgr.snapshot_inventory(bot)
          can_pillar = !InventoryMgr.best_disposable_scaffold(inv, reserve_cobble: reserve_cobblestone).nil?

          goal = Nav::BlockPos.new(target.x, target.y, target.z)
          opts = Nav::PathOptions.new(
            allow_dig: true,
            allow_bridge: false,
            allow_pillar: can_pillar,
            goal_tolerance: 2,
            reserve_cobblestone: reserve_cobblestone,
          )
          Nav::Executor.navigate_to(bot, goal, trace, opts)
          return true if (target.centered_3d - bot.eyes).length <= 4.0

          begin
            bot.move_to(target.centered_floor.with_y(bot.location.y), stuck_timeout_ticks: 25)
          rescue Rosegold::Physics::MovementStuck
            # Best effort
          end
          (target.centered_3d - bot.eyes).length <= 4.3
        end
      {% end %}
    end

    module Smelt
      FUEL_PRIORITY = ["coal", "charcoal"] + InventoryMgr::WOOD_PLANKS + InventoryMgr::WOOD_LOGS + ["stick"]

      def self.pick_fuel(inv : Hash(String, Int32), requested : String = "auto") : String?
        clean = requested.lchop("minecraft:").strip
        norm_inv = Hash(String, Int32).new(0)
        inv.each do |k, v|
          norm_inv[k.lchop("minecraft:")] += v if v > 0
        end

        if !clean.empty? && clean != "auto"
          have = norm_inv.fetch(clean, 0)
          min_needed = clean == "stick" ? 2 : 1
          return clean if have >= min_needed
        end
        FUEL_PRIORITY.find do |f|
          min_needed = f == "stick" ? 2 : 1
          norm_inv.fetch(f, 0) >= min_needed
        end
      end

      def self.has_fuel?(inv : Hash(String, Int32)) : Bool
        !pick_fuel(inv).nil?
      end

      def self.fuel_needed_for(fuel : String, count : Int32) : Int32
        case fuel
        when "coal", "charcoal"
          Math.max(1, (count + 7) // 8)
        when "stick"
          count * 2
        else
          # Planks and logs smelt 1.5 items each
          Math.max(1, (count * 2 + 2) // 3)
        end
      end

      def self.run(
        bot,
        input_item : String,
        count : Int32 = 1,
        fuel : String = "auto",
        trace : Telemetry::Trace? = nil,
        pickup_station : Bool = false,
      ) : ToolExecution
        Safety.check_and_react(bot, trace)
        clean_input = input_item.lchop("minecraft:")

        inv = InventoryMgr.snapshot_inventory(bot)
        have_input = inv.fetch(clean_input, 0)
        if have_input <= 0
          return ToolExecution.new(false, "Cannot smelt: no #{clean_input} in inventory")
        end

        resolved_fuel = pick_fuel(inv, fuel)
        unless resolved_fuel
          return ToolExecution.new(false, "Cannot smelt #{clean_input}: no fuel in inventory")
        end

        {% if @top_level.has_constant?("Rosegold") %}
          if bot.find_block("furnace", radius: 16).nil? && bot.inventory.count("furnace") == 0 && bot.inventory.count("cobblestone") >= 8
            Craft.run(bot, "furnace", 1, trace, pickup_station: pickup_station)
          end
        {% end %}

        furnace_pos, placed_furnace = Craft.find_or_place_station(bot, "furnace", trace)
        {% if @top_level.has_constant?("Rosegold") %}
          if furnace_pos && !Craft.navigate_near(bot, furnace_pos, trace)
            if bot.inventory.count("furnace") == 0 && bot.inventory.count("cobblestone") >= 8
              Craft.run(bot, "furnace", 1, trace, pickup_station: pickup_station)
            end
            if local_pos = Craft.place_station_nearby(bot, "furnace", allow_clear: true)
              furnace_pos = local_pos
              placed_furnace = true
            end
          end
        {% end %}
        unless furnace_pos
          return ToolExecution.new(false, "Cannot smelt #{clean_input}: no furnace nearby or in inventory")
        end

        smelt_qty = Math.min(count, have_input)
        fuel_qty = Math.min(fuel_needed_for(resolved_fuel, smelt_qty), inv.fetch(resolved_fuel, 0))
        smelted_count = 0
        smelted_item = ""

        begin
          bot.stop_digging
          bot.look_at(furnace_pos.centered_3d)
          bot.wait_tick if bot.connected?

          bot.open_container_handle(5.seconds) do |handle|
            furnace = handle.as_furnace
            raise "Opened container is not a furnace" unless furnace

            # Load ingredient into slot 0
            if src = handle.find_in_inventory(clean_input)
              handle.pickup(src.slot_number, smelt_qty)
              handle.put_down(0, smelt_qty)
              handle.put_down(src.slot_number) unless handle.menu.cursor.empty?
              bot.wait_ticks(2) if bot.connected?
            end

            # Load fuel into slot 1
            if fsrc = handle.find_in_inventory(resolved_fuel)
              handle.pickup(fsrc.slot_number, fuel_qty)
              handle.put_down(1, fuel_qty)
              handle.put_down(fsrc.slot_number) unless handle.menu.cursor.empty?
              bot.wait_ticks(2) if bot.connected?
            end

            # Wait for smelting progress up to bounded timeout (~10s = 200 ticks per item)
            max_wait_ticks = Math.min(smelt_qty * 220 + 100, 2400)
            waited = 0
            empty_ingredient_ticks = 0
            while bot.connected? && !bot.dead? && waited < max_wait_ticks
              bot.wait_ticks(10)
              waited += 10
              res = furnace.result
              if !res.empty? && res.count.to_i32 >= smelt_qty
                break
              end
              if furnace.ingredient.empty?
                empty_ingredient_ticks += 10
                # Wait up to 230 ticks after the last ingredient enters the active slot
                # so the final item (for example raw_iron -> iron_ingot) finishes smelting.
                break if furnace.fuel.empty? && empty_ingredient_ticks >= 40
                break if empty_ingredient_ticks >= 230
              else
                empty_ingredient_ticks = 0
              end
            end

            res = furnace.result
            unless res.empty?
              smelted_item = res.name
              smelted_count = res.count.to_i32
              handle.quick_move(2)
              bot.wait_ticks(2) if bot.connected?
            end
          end
        rescue ex
          return ToolExecution.new(
            false,
            "Smelting #{clean_input} failed: #{ex.message}",
            {
              "input"          => JSON::Any.new(clean_input),
              "fuel"           => JSON::Any.new(resolved_fuel),
              "placed_furnace" => JSON::Any.new(placed_furnace),
            },
          )
        end

        inv_after = InventoryMgr.snapshot_inventory(bot)
        inv_delta = if !smelted_item.empty?
                      Math.max(0, inv_after.fetch(smelted_item, 0) - inv.fetch(smelted_item, 0))
                    else
                      0
                    end
        confirmed_count = Math.max(0, Math.max(smelted_count, inv_delta))
        died = bot.dead?
        ok = !died && confirmed_count > 0
        details = {
          "input"          => JSON::Any.new(clean_input),
          "fuel"           => JSON::Any.new(resolved_fuel),
          "smelted_item"   => JSON::Any.new(smelted_item),
          "smelted_count"  => JSON::Any.new(confirmed_count.to_i64),
          "placed_furnace" => JSON::Any.new(placed_furnace),
          "died"           => JSON::Any.new(died),
        }
        {% if @top_level.has_constant?("Rosegold") %}
          if pickup_station && ok && furnace_pos && (placed_furnace || bot.inventory.count("furnace") == 0)
            picked_up = Craft.pickup_station_block(bot, furnace_pos, "furnace")
            details["picked_up_furnace"] = JSON::Any.new(picked_up)
          end
        {% end %}
        summary = if died
                    "Smelted #{confirmed_count} items from #{clean_input} (died during call)"
                  elsif ok
                    "Smelted #{confirmed_count}x #{smelted_item} from #{clean_input} using #{resolved_fuel}"
                  else
                    "Smelted 0 items from #{clean_input}"
                  end
        ToolExecution.new(ok, summary, details)
      end
    end
  end
end
