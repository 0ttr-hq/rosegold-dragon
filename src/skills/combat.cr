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
          mob_deadline = Time.instant + 15.seconds
          stuck_count = 0

          while bot.connected? && !bot.dead? && Time.instant < deadline && Time.instant < mob_deadline
            interrupt = Safety.check_and_react(bot, trace)
            break if interrupt == Safety::InterruptKind::RetreatHostile || interrupt == Safety::InterruptKind::EscapeFireLava

            ent = bot.entity(target_id)
            if ent.nil?
              kills += 1
              collect_loot_near(bot, last_pos)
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
          collect_loot_near(bot, bot.location)
          food_after = InventoryMgr.total_food_count(InventoryMgr.snapshot_inventory(bot))
        end
        food_gained = food_after - food_before
        ok = kills > 0 || food_gained > 0

        details = {
          "mob_type"    => JSON::Any.new(mob_type),
          "requested"   => JSON::Any.new(count.to_i64),
          "kills"       => JSON::Any.new(kills.to_i64),
          "food_before" => JSON::Any.new(food_before.to_i64),
          "food_after"  => JSON::Any.new(food_after.to_i64),
          "food_gained" => JSON::Any.new(food_gained.to_i64),
        }
        summary = if ok
                    "Hunted #{kills}/#{count} #{mob_type} (food #{food_before}->#{food_after})"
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

      private def self.collect_loot_near(bot, pos : Rosegold::Vec3d) : Nil
        begin
          bot.move_to(pos.with_y(bot.location.y), stuck_timeout_ticks: 20)
        rescue Rosegold::Physics::MovementStuck
          # Continue to item scan
        end

        18.times do
          break unless bot.connected?
          if item_ent = bot.nearest_entity(max_distance: 6.0) { |e| e.type == "item" }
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
    end
  end
end
