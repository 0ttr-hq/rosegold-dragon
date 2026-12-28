require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "../brain/memory"
require "./inventory_mgr"
require "./safety"
require "./shield"
require "./combat"

module RosegoldDragon
  module Skills
    module Blaze
      def self.check_preconditions(
        health : Float64,
        inv : Hash(String, Int32),
        offhand_shield : Bool = false,
      ) : String?
        return "health too low (#{health.round(1)} < 14)" if health < 14.0
        return "no food in inventory" if InventoryMgr.total_food_count(inv) <= 0
        return "no weapon in inventory" unless InventoryMgr.best_weapon(inv)
        return "need at least 16 cobblestone (have #{inv.fetch("cobblestone", 0)})" if inv.fetch("cobblestone", 0) < 16
        nil
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.fight(
          bot,
          count : Int32 = 6,
          max_time_s : Int32 = 120,
          memory : Brain::Memory? = nil,
          trace : Telemetry::Trace? = nil,
        ) : ToolExecution
          inv = InventoryMgr.snapshot_inventory(bot)
          if reason = check_preconditions(bot.health.to_f64, inv, Shield.has_equipped?(bot))
            return ToolExecution.new(false, "Blaze fight precondition failed: #{reason}", {
              "reason" => JSON::Any.new(reason),
            })
          end

          rods_before = bot.inventory.count("blaze_rod")
          target_total = rods_before + count
          deadline = Time.instant + max_time_s.seconds
          profile = Nav::Hazards.profile(bot.world.name)

          Shield.equip_offhand(bot)
          weapon = InventoryMgr.equip_best_weapon(bot)
          cd_ticks = Combat.cooldown_ticks_for(weapon)

          # Approach spawner if known (or fortress / nearest blaze).
          spawner_pos = if wp = memory.try(&.get("spawner"))
                          Nav::BlockPos.new(wp.x, wp.y, wp.z)
                        elsif hit = bot.find_block("spawner", radius: 48)
                          sp = Nav::BlockPos.new(hit.position.x, hit.position.y, hit.position.z)
                          memory.try &.set("spawner", bot.world.name, sp.x, sp.y, sp.z)
                          sp
                        elsif b_ent = bot.nearest_entity(max_distance: 48.0) { |e| e.type == "blaze" }
                          Nav::BlockPos.new(b_ent.position.x.floor.to_i32, b_ent.position.y.floor.to_i32, b_ent.position.z.floor.to_i32)
                        elsif fwp = memory.try(&.get("fortress"))
                          Nav::BlockPos.new(fwp.x, fwp.y, fwp.z)
                        end

          unless spawner_pos
            return ToolExecution.new(false, "No blaze spawner or blaze found nearby", {
              "rods_before" => JSON::Any.new(rods_before.to_i64),
            })
          end

          feet_vec = bot.location.block
          if Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z).euclid(spawner_pos) > 12.0
            opts = Nav::PathOptions.new(allow_dig: true, allow_bridge: true, allow_pillar: false, max_nodes: 2500, goal_tolerance: 8, hazard_profile: profile)
            Nav::Executor.navigate_to(bot, spawner_pos, trace, opts)
          end

          # Build a 2-high cobblestone alcove with one open side facing the spawner.
          build_alcove(bot, spawner_pos)

          shield_raised = false
          cooldown_left = 0
          kills = 0
          last_blaze_ids = Set(UInt32).new
          retreated_low_hp = false

          begin
            while bot.connected? && !bot.dead? && bot.inventory.count("blaze_rod") < target_total && Time.instant < deadline
              if bot.health.to_f64 <= 8.0
                retreated_low_hp = true
                Shield.lower(bot) if shield_raised
                shield_raised = false
                Combat.eat_food(bot, trace)
                break
              end

              loc = bot.location
              blazes = bot.entities.select { |e| e.type == "blaze" }
              current_ids = blazes.map(&.id).to_set
              killed_now = last_blaze_ids - current_ids
              kills += killed_now.size unless killed_now.empty?
              last_blaze_ids = current_ids

              # Cap of 2 blazes within 10 blocks: hold shield and retreat behind cover.
              close_blazes = blazes.select { |e| (e.position - loc).length <= 10.0 }
              if close_blazes.size > 2
                shield_raised = Shield.raise(bot) unless shield_raised
                bot.wait_ticks(5)
                next
              end

              # Check incoming fireballs.
              fireball_closing = bot.entities.any? do |e|
                (e.type == "small_fireball" || e.type == "fireball") &&
                  Safety.closing_projectile?(
                    loc.x, loc.y + 1.0, loc.z,
                    e.position.x, e.position.y, e.position.z,
                    e.velocity.x, e.velocity.y, e.velocity.z,
                    max_dist: 24.0,
                  )
              end

              if fireball_closing
                shield_raised = Shield.raise(bot) unless shield_raised
                bot.wait_ticks(2)
                cooldown_left = Math.max(0, cooldown_left - 2)
                next
              end

              nearest_blaze = blazes.min_by? { |e| (e.position - loc).length }
              if nearest_blaze
                dist = (nearest_blaze.position - loc).length
                if dist <= 3.2 && cooldown_left == 0
                  if shield_raised
                    Shield.lower(bot)
                    shield_raised = false
                  end
                  InventoryMgr.equip_best_weapon(bot)
                  bot.attack(nearest_blaze.position.plus(0.0, 0.9, 0.0))
                  cooldown_left = cd_ticks
                  shield_raised = Shield.raise(bot) if Shield.has_equipped?(bot)
                elsif dist > 6.0
                  # Stay in cover; do not chase blazes into open air.
                  shield_raised = Shield.raise(bot) unless shield_raised
                  bot.wait_ticks(4)
                  cooldown_left = Math.max(0, cooldown_left - 4)
                else
                  bot.look_at(nearest_blaze.position.plus(0.0, 0.9, 0.0))
                  bot.wait_ticks(2)
                  cooldown_left = Math.max(0, cooldown_left - 2)
                end
              else
                if shield_raised
                  Shield.lower(bot)
                  shield_raised = false
                end
                # Collect blaze_rod item drops within 8 blocks when no blaze is tracked nearby.
                if item_ent = bot.nearest_entity(max_distance: 8.0) { |e| e.type == "item" }
                  floor = bot.block_at(item_ent.position.block.down).try(&.name)
                  if floor && !Nav::WorldView.non_solid_block?(floor) && !Nav::Hazards.hazard?(floor)
                    begin
                      bot.move_to(item_ent.position.with_y(bot.location.y), stuck_timeout_ticks: 15)
                    rescue Rosegold::Physics::MovementStuck
                      bot.wait_tick
                    end
                  end
                else
                  bot.wait_ticks(5)
                end
              end
            end
          ensure
            Shield.lower(bot) if shield_raised && bot.connected?
          end

          rods_after = bot.inventory.count("blaze_rod")
          gained = Math.max(0, rods_after - rods_before)
          died = bot.dead?
          ok = !died && (gained >= count || rods_after >= 6)

          details = {
            "requested"        => JSON::Any.new(count.to_i64),
            "rods_before"      => JSON::Any.new(rods_before.to_i64),
            "rods_after"       => JSON::Any.new(rods_after.to_i64),
            "gained"           => JSON::Any.new(gained.to_i64),
            "kills"            => JSON::Any.new(kills.to_i64),
            "died"             => JSON::Any.new(died),
            "retreated_low_hp" => JSON::Any.new(retreated_low_hp),
          }
          summary = if died
                      "Blaze fight collected #{gained}/#{count} rod(s) (died during call, total=#{rods_after}, kills=#{kills}, low_hp_retreat=#{retreated_low_hp})"
                    else
                      "Blaze fight collected #{gained}/#{count} rod(s) (total=#{rods_after}, kills=#{kills}, low_hp_retreat=#{retreated_low_hp})"
                    end
          ToolExecution.new(ok, summary, details)
        end

        private def self.build_alcove(bot, facing_target : Nav::BlockPos) : Nil
          feet = bot.location.block
          dx = facing_target.x - feet.x
          dz = facing_target.z - feet.z
          open_dir = if dx.abs >= dz.abs
                       dx >= 0 ? {1, 0} : {-1, 0}
                     else
                       dz >= 0 ? {0, 1} : {0, -1}
                     end

          [{1, 0}, {-1, 0}, {0, 1}, {0, -1}].each do |ox, oz|
            next if {ox, oz} == open_dir
            [0, 1].each do |dy|
              pos = Nav::BlockPos.new(feet.x + ox, feet.y + dy, feet.z + oz)
              place_cobble(bot, pos)
            end
          end

          # Cap roof at y+2.
          place_cobble(bot, Nav::BlockPos.new(feet.x, feet.y + 2, feet.z))
        end

        private def self.place_cobble(bot, target : Nav::BlockPos) : Nil
          vec = Rosegold::Vec3i.new(target.x, target.y, target.z)
          cur = bot.block_at(vec)
          return if cur && !Nav::WorldView.non_solid_block?(cur.name)
          return unless InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
          support = Nav::Executor.find_placement_support(bot, target)
          return unless support
          against, face = support
          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.place_block_against(against, face)
          bot.wait_ticks(2) if bot.connected?
        end
      {% end %}
    end
  end
end
