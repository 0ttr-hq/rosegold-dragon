require "../tool_execution"
require "../nav/world_view"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "./inventory_mgr"
require "./safety"

module RosegoldDragon
  module Skills
    module Combat
      PASSIVE_FOOD_MOBS = Set{
        "cow",
        "pig",
        "sheep",
        "chicken",
        "rabbit",
      }

      def self.cooldown_ticks_for(weapon : String?) : Int32
        return 10 unless weapon
        return 13 if weapon.ends_with?("_sword")
        return 20 if weapon.ends_with?("_axe")
        12
      end

      def self.matches_mob_type?(entity_type : String?, filter : String) : Bool
        return false unless entity_type
        clean_ent = entity_type.lchop("minecraft:").downcase
        clean_filter = filter.lchop("minecraft:").downcase
        if clean_filter == "food" || clean_filter == "passive" || clean_filter == "any"
          PASSIVE_FOOD_MOBS.includes?(clean_ent)
        else
          clean_ent == clean_filter
        end
      end

      def self.hunt_mobs(
        bot,
        mob_type : String = "food",
        count : Int32 = 2,
        max_time_s : Int32 = 30,
        trace : Telemetry::Trace? = nil,
      ) : ToolExecution
        deadline = Time.instant + max_time_s.seconds
        kills = 0
        food_before = InventoryMgr.total_food_count(InventoryMgr.snapshot_inventory(bot))
        blacklist = Set(UInt32).new

        clean_filter = mob_type.lchop("minecraft:").downcase
        is_food_hunt = clean_filter == "food" || clean_filter == "passive" || clean_filter == "any" || PASSIVE_FOOD_MOBS.includes?(clean_filter)
        loot_collected = false

        while bot.connected? && !bot.dead? && kills < count && Time.instant < deadline
          Safety.check_and_react(bot, trace)
          break unless bot.connected? && !bot.dead?

          target = bot.nearest_entity(max_distance: 64.0) do |e|
            matches_mob_type?(e.type, mob_type) && !blacklist.includes?(e.id)
          end
          break unless target

          weapon = InventoryMgr.equip_best_weapon(bot)
          cd_ticks = cooldown_ticks_for(weapon)
          target_id = target.id
          last_pos = target.position
          food_before_kill = InventoryMgr.total_food_count(InventoryMgr.snapshot_inventory(bot))
          mob_deadline = Time.instant + 15.seconds
          stuck_count = 0

          while bot.connected? && !bot.dead? && Time.instant < deadline && Time.instant < mob_deadline
            interrupt = Safety.check_and_react(bot, trace)
            break if interrupt == Safety::InterruptKind::RetreatHostile || interrupt == Safety::InterruptKind::EscapeFireLava

            ent = bot.entity(target_id)
            if ent.nil?
              kills += 1
              got = collect_loot_near(bot, last_pos, food_before_kill, is_food_hunt, trace)
              loot_collected = true if got
              break
            end

            last_pos = ent.position
            dist = (ent.position - bot.location).length

            if dist <= 3.2
              bot.attack(ent.position.plus(0.0, 0.7, 0.0))
              bot.wait_ticks(cd_ticks) if bot.connected?
              stuck_count = 0
            elsif dist > 6.5
              goal = Nav::BlockPos.new(
                ent.position.x.floor.to_i32,
                ent.position.y.floor.to_i32,
                ent.position.z.floor.to_i32,
              )
              opts = Nav::PathOptions.new(
                allow_dig: false,
                allow_bridge: false,
                allow_pillar: false,
                max_nodes: 1600,
                max_radius: 64,
                goal_tolerance: 3,
              )
              reached = Nav::Executor.navigate_to(bot, goal, trace, opts)
              unless reached
                stuck_count += 1
                begin
                  bot.move_to(ent.position.with_y(bot.location.y), stuck_timeout_ticks: 15)
                rescue Rosegold::Physics::MovementStuck
                  blacklist << target_id
                  break
                end
                if stuck_count >= 2
                  blacklist << target_id
                  break
                end
              end
            else
              begin
                bot.move_to(ent.position.with_y(bot.location.y), stuck_timeout_ticks: 15)
              rescue Rosegold::Physics::MovementStuck
                stuck_count += 1
                bot.start_jump
                bot.wait_ticks(4) if bot.connected?
                bot.stop_jump
                if stuck_count >= 2
                  blacklist << target_id
                  break
                end
              end
            end
          end

          # If we timed out on this single mob without killing it, blacklist it so we try another
          if !bot.entity(target_id).nil?
            blacklist << target_id
          end
        end

        # Opportunistically pick up any nearby food item drops left on the ground
        food_after = InventoryMgr.total_food_count(InventoryMgr.snapshot_inventory(bot))
        if food_after == food_before && kills > 0
          got = collect_loot_near(bot, bot.location, food_before, is_food_hunt, trace)
          loot_collected = true if got
          food_after = InventoryMgr.total_food_count(InventoryMgr.snapshot_inventory(bot))
        end
        food_gained = Math.max(0, food_after - food_before)
        loot_collected = true if food_gained > 0
        died = bot.dead?
        ok = !died && (is_food_hunt ? food_gained > 0 : (kills > 0 || food_gained > 0))

        details = {
          "mob_type"       => JSON::Any.new(mob_type),
          "requested"      => JSON::Any.new(count.to_i64),
          "kills"          => JSON::Any.new(kills.to_i64),
          "food_before"    => JSON::Any.new(food_before.to_i64),
          "food_after"     => JSON::Any.new(food_after.to_i64),
          "food_gained"    => JSON::Any.new(food_gained.to_i64),
          "died"           => JSON::Any.new(died),
          "loot_collected" => JSON::Any.new(loot_collected),
        }
        summary = if died
                    "Hunted #{kills}/#{count} #{mob_type} (died during call, food #{food_before}->#{food_after})"
                  elsif ok
                    "Hunted #{kills}/#{count} #{mob_type} (food #{food_before}->#{food_after})"
                  elsif kills > 0 && is_food_hunt
                    "Hunted #{kills}/#{count} #{mob_type} but collected no food drops (food #{food_before}->#{food_after})"
                  else
                    "No #{mob_type} mobs hunted within 64m (food #{food_before}); call explore(distance=24) to search new terrain"
                  end
        ToolExecution.new(ok, summary, details)
      end

      def self.eat_food(bot, trace : Telemetry::Trace? = nil) : ToolExecution
        inv = InventoryMgr.snapshot_inventory(bot)
        food_item = InventoryMgr.best_food(inv)
        unless food_item
          return ToolExecution.new(false, "No food available in inventory")
        end

        food_before = bot.food.to_i32
        health_before = bot.health.to_f64.round(2)

        bot.stop_digging
        bot.wait_tick if bot.connected?

        ate = false
        if bot.should_eat?
          begin
            bot.eat!
            ate = true
          rescue
            ate = false
          end
        end

        unless ate
          if bot.food < 20 || food_item == "golden_apple"
            if bot.inventory.pick(food_item)
              begin
                bot.start_using_hand(:main_hand)
                bot.wait_ticks(35) if bot.connected?
                ate = true
              ensure
                bot.stop_using_hand if bot.connected?
              end
              bot.wait_tick if bot.connected?
            end
          else
            # Already full food; no-op success
            ate = true
          end
        end

        food_after = bot.food.to_i32
        health_after = bot.health.to_f64.round(2)
        details = {
          "food_item"     => JSON::Any.new(food_item),
          "food_before"   => JSON::Any.new(food_before.to_i64),
          "food_after"    => JSON::Any.new(food_after.to_i64),
          "health_before" => JSON::Any.new(health_before),
          "health_after"  => JSON::Any.new(health_after),
        }
        summary = "Ate #{food_item} (food #{food_before}->#{food_after}, hp #{health_before}->#{health_after})"
        ToolExecution.new(ate, summary, details)
      end

      private def self.collect_loot_near(
        bot,
        pos : Rosegold::Vec3d,
        food_before_kill : Int32,
        track_food : Bool,
        trace : Telemetry::Trace?,
      ) : Bool
        loc = bot.location
        horiz = Math.hypot(pos.x - loc.x, pos.z - loc.z)
        if horiz > 3.0 || (pos.y - loc.y).abs >= 0.8
          goal = Nav::BlockPos.new(pos.x.floor.to_i32, pos.y.floor.to_i32, pos.z.floor.to_i32)
          opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, max_nodes: 1200, goal_tolerance: 1)
          Nav::Executor.navigate_to(bot, goal, trace, opts)
        else
          begin
            bot.move_to(pos.with_y(loc.y), stuck_timeout_ticks: 20)
          rescue Rosegold::Physics::MovementStuck
            # Continue to item wait loop
          end
        end

        waited = 0
        empty_ticks = 0
        while bot.connected? && !bot.dead? && waited < 45
          if item_ent = bot.nearest_entity(max_distance: 8.0) { |e| e.type == "item" }
            empty_ticks = 0
            cur = bot.location
            idist = Math.hypot(item_ent.position.x - cur.x, item_ent.position.z - cur.z)
            if idist > 3.5 || (item_ent.position.y - cur.y).abs >= 0.8
              igoal = Nav::BlockPos.new(item_ent.position.x.floor.to_i32, item_ent.position.y.floor.to_i32, item_ent.position.z.floor.to_i32)
              iopts = Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, max_nodes: 800, goal_tolerance: 0)
              Nav::Executor.navigate_to(bot, igoal, trace, iopts)
            else
              begin
                bot.move_to(item_ent.position.with_y(cur.y), stuck_timeout_ticks: 15)
              rescue Rosegold::Physics::MovementStuck
                bot.start_jump
                bot.wait_ticks(4) if bot.connected?
                bot.stop_jump if bot.connected?
              end
            end
            bot.wait_ticks(2) if bot.connected?
            waited += 4
          else
            if track_food && InventoryMgr.total_food_count(InventoryMgr.snapshot_inventory(bot)) > food_before_kill
              break
            end
            bot.wait_ticks(2) if bot.connected?
            waited += 2
            empty_ticks += 2
            break if waited >= 25 && empty_ticks >= 10
          end
        end

        bot.wait_ticks(2) if bot.connected?
        InventoryMgr.total_food_count(InventoryMgr.snapshot_inventory(bot)) > food_before_kill
      end
    end
  end
end
