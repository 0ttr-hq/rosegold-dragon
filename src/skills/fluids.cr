require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "../brain/memory"
require "./safety"

module RosegoldDragon
  module Skills
    module Fluids
      SHORE_STAND_OFFSETS = [
        # Distance-1 cardinal shore stands (same level)
        {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
        # Diagonal shore stands (same level)
        {1, 0, 1}, {-1, 0, 1}, {1, 0, -1}, {-1, 0, -1},
        # Distance-1 cardinal shore stands (one block above)
        {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
        # Diagonal shore stands (one block above)
        {1, 1, 1}, {-1, 1, 1}, {1, 1, -1}, {-1, 1, -1},
        # Distance-2 cardinal stands (same level, then one block above)
        {2, 0, 0}, {-2, 0, 0}, {0, 0, 2}, {0, 0, -2},
        {2, 1, 0}, {-2, 1, 0}, {0, 1, 2}, {0, 1, -2},
        # Distance-3 cardinal stands (same level)
        {3, 0, 0}, {-3, 0, 0}, {0, 0, 3}, {0, 0, -3},
      ]

      struct SourceCandidate
        getter pos : Nav::BlockPos
        getter air_above : Bool

        def initialize(@pos : Nav::BlockPos, @air_above : Bool = false)
        end
      end

      def self.default_max_time_s(fluid : String) : Int32
        fluid.lchop("minecraft:").downcase == "water" ? 45 : 60
      end

      def self.filter_excluded_sources(
        candidates : Array(SourceCandidate),
        exclude : Set(Nav::BlockPos)?,
        exclude_radius : Int32 = 2,
      ) : Array(SourceCandidate)
        return candidates if exclude.nil? || exclude.empty?
        candidates.reject do |cand|
          exclude.any? { |ex| cand.pos.manhattan(ex) <= exclude_radius }
        end
      end

      def self.air_block?(name : String?) : Bool
        return false unless name
        clean = name.lchop("minecraft:")
        clean == "air" || clean == "cave_air" || clean == "void_air"
      end

      def self.approach_waypoint(
        from : Nav::BlockPos,
        to : Nav::BlockPos,
        max_leg : Int32 = 16,
        max_drop : Int32 = 8,
      ) : Nav::BlockPos
        leg_limit = Math.max(1, max_leg)
        drop_limit = Math.max(0, max_drop)
        dx = (to.x - from.x).to_f64
        dy = (to.y - from.y).to_f64
        dz = (to.z - from.z).to_f64
        dist = Math.sqrt(dx * dx + dy * dy + dz * dz)
        return to if dist <= 1e-6

        scale = dist > leg_limit ? (leg_limit.to_f64 / dist) : 1.0
        step_x = (dx * scale).round.to_i32
        step_y = (dy * scale).round.to_i32
        step_z = (dz * scale).round.to_i32
        step_y = -drop_limit if step_y < -drop_limit

        from.plus(step_x, step_y, step_z)
      end

      def self.order_source_candidates(
        candidates : Array(SourceCandidate),
        bot_x : Float64,
        bot_y : Float64,
        bot_z : Float64,
      ) : Array(SourceCandidate)
        candidates.sort_by do |cand|
          dx = (cand.pos.x + 0.5) - bot_x
          dy = (cand.pos.y + 0.5) - bot_y
          dz = (cand.pos.z + 0.5) - bot_z
          dist_sq = dx * dx + dy * dy + dz * dz
          {cand.air_above ? 0 : 1, dist_sq}
        end
      end

      def self.stale_lava_waypoint?(
        wp : Brain::Waypoint,
        bot_x : Float64,
        bot_y : Float64,
        bot_z : Float64,
        found_sources : Int32,
        scan_radius : Int32 = 16,
      ) : Bool
        return false if found_sources > 0
        dx = (wp.x + 0.5) - bot_x
        dy = (wp.y + 0.5) - bot_y
        dz = (wp.z + 0.5) - bot_z
        Math.sqrt(dx * dx + dy * dy + dz * dz) <= scan_radius.to_f64
      end

      def self.source_block?(
        name : String,
        properties : Hash(String, String),
        expected_fluid : String,
      ) : Bool
        clean_name = name.lchop("minecraft:")
        clean_expected = expected_fluid.lchop("minecraft:")
        return false unless clean_name == clean_expected
        properties["level"]? == "0"
      end

      def self.blocking_blocks_on_ray(
        world : Nav::WorldView,
        eyes_x : Float64,
        eyes_y : Float64,
        eyes_z : Float64,
        target : Nav::BlockPos,
      ) : Array(Nav::BlockPos)
        dx = (target.x + 0.5) - eyes_x
        dy = (target.y + 0.5) - eyes_y
        dz = (target.z + 0.5) - eyes_z
        dist = Math.sqrt(dx * dx + dy * dy + dz * dz)
        return [] of Nav::BlockPos if dist <= 1e-6

        steps = Math.max((dist / 0.25).ceil.to_i, 1)
        blockers = [] of Nav::BlockPos
        seen = Set(Nav::BlockPos).new

        (1...steps).each do |i|
          t = i.to_f64 / steps
          bx = (eyes_x + dx * t).floor.to_i
          by = (eyes_y + dy * t).floor.to_i
          bz = (eyes_z + dz * t).floor.to_i
          pos = Nav::BlockPos.new(bx, by, bz)
          next if pos == target || seen.includes?(pos)
          seen.add(pos)
          blockers << pos if world.solid?(pos)
        end

        blockers
      end

      def self.lava_beneath_column?(
        world : Nav::WorldView,
        x : Int32,
        y : Int32,
        z : Int32,
        max_depth : Int32 = 4,
      ) : Bool
        1.upto(max_depth) do |depth|
          cy = y - depth
          break if cy < world.min_y
          name = world.block_name(x, cy, z)
          next unless name
          clean = name.lchop("minecraft:")
          return true if clean == "lava" || clean == "flowing_lava"
          return false unless Nav::WorldView.non_solid_block?(clean)
        end
        false
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.find_source_blocks(
          bot,
          fluid : String,
          radius : Int32 = 48,
          limit : Int32 = 32,
          exclude : Set(Nav::BlockPos)? = nil,
        ) : Array(Rosegold::Vec3i)
          clean = fluid.lchop("minecraft:")
          hits = bot.find_blocks(clean, radius: radius, limit: limit)
          Fiber.yield
          candidates = [] of SourceCandidate
          hits.each_with_index do |snap, idx|
            Fiber.yield if idx > 0 && (idx & 255) == 0
            if source_block?(snap.name, snap.properties, clean)
              above = bot.block_at(snap.position.up).try(&.name)
              pos = Nav::BlockPos.new(snap.position.x, snap.position.y, snap.position.z)
              candidates << SourceCandidate.new(pos, air_block?(above))
            end
          end
          candidates = filter_excluded_sources(candidates, exclude)
          loc = bot.location
          ordered = order_source_candidates(candidates, loc.x, loc.y, loc.z)
          ordered.map { |cand| Rosegold::Vec3i.new(cand.pos.x, cand.pos.y, cand.pos.z) }
        end

        def self.collect(
          bot,
          fluid : String,
          trace : Telemetry::Trace? = nil,
          memory : Brain::Memory? = nil,
          max_radius : Int32 = 48,
          max_time_s : Int32? = nil,
          exclude : Set(Nav::BlockPos)? = nil,
        ) : ToolExecution
          clean = fluid.lchop("minecraft:").downcase
          filled_item = "#{clean}_bucket"
          budget_s = max_time_s || default_max_time_s(clean)
          deadline = Time.instant + budget_s.seconds

          if bot.inventory.count("bucket") <= 0
            return ToolExecution.new(false, "Cannot collect #{clean}: no empty bucket in inventory", {
              "fluid" => JSON::Any.new(clean),
            })
          end

          failed_sources = Set(Nav::BlockPos).new
          exclude.try { |ex| failed_sources.concat(ex) }

          sources = find_source_blocks(bot, clean, radius: max_radius, limit: 32, exclude: failed_sources)
          wp_timed_out = false
          if sources.empty? && clean == "lava" && memory
            if wp = memory.get("lava_pool")
              wp_block = Nav::BlockPos.new(wp.x, wp.y, wp.z)
              wp_excluded = failed_sources.any? { |ex| wp_block.manhattan(ex) <= 2 }
              if !wp_excluded && wp.dimension == bot.world.name.lchop("minecraft:")
                wp_vec = Rosegold::Vec3i.new(wp.x, wp.y, wp.z)
                wp_status = approach_source(bot, wp_vec, deadline, trace)
                wp_timed_out = wp_status == :timeout
                sources = find_source_blocks(bot, clean, radius: 16, limit: 16, exclude: failed_sources)
                loc = bot.location
                if stale_lava_waypoint?(wp, loc.x, loc.y, loc.z, sources.size, scan_radius: 16)
                  memory.delete("lava_pool")
                end
              end
            end
          end

          if sources.empty?
            empty_reason = wp_timed_out ? "timeout" : "no_path"
            return ToolExecution.new(false, "No #{clean} source block found within #{max_radius} blocks (reason=#{empty_reason})", {
              "fluid"  => JSON::Any.new(clean),
              "reason" => JSON::Any.new(empty_reason),
            })
          end

          if clean == "lava" && memory
            first = sources.first
            memory.set("lava_pool", bot.world.name, first.x, first.y, first.z)
          end

          attempts = 0
          block_changed = false
          inv_changed = false
          target_pos = sources.first
          failure_reason = "no_path"
          profile = Nav::Hazards.profile(bot.world.name)

          sources.first(3).each do |src|
            break if attempts >= 3 || !bot.connected? || bot.dead? || Time.instant >= deadline
            src_block = Nav::BlockPos.new(src.x, src.y, src.z)
            next if failed_sources.any? { |ex| src_block.manhattan(ex) <= 2 }
            target_pos = src
            approach_status = :ok

            if (src.centered_3d - bot.location).length > 6.0
              approach_status = approach_source(bot, src, deadline, trace)
              if approach_status == :timeout
                failure_reason = "timeout"
                break
              end
              break unless bot.connected? && !bot.dead?
            end

            # Re-scan for closer sources within 8 blocks after approaching.
            near_sources = find_source_blocks(bot, clean, radius: 8, limit: 16, exclude: failed_sources)
            active_src = near_sources.first? || src
            target_pos = active_src
            if clean == "lava" && memory && active_src != src
              memory.set("lava_pool", bot.world.name, active_src.x, active_src.y, active_src.z)
            end

            stands = stand_positions_around(bot, active_src)

            if stands.empty?
              attempts += 1
              Safety.check_and_react(bot, trace)
              break unless bot.connected? && !bot.dead? && Time.instant < deadline

              # Try digging horizontally/vertically toward the source first.
              if dig_toward_source(bot, active_src, trace, deadline) && bot.connected? && !bot.dead? && Time.instant < deadline
                # Re-check stands after clearing some rock.
                refreshed_stands = stand_positions_around(bot, active_src)
                unless refreshed_stands.empty?
                  goal = Nav::BlockPos.new(refreshed_stands.first.x, refreshed_stands.first.y, refreshed_stands.first.z)
                  walk_opts = Nav::PathOptions.new(
                    allow_dig: true,
                    allow_bridge: false,
                    allow_pillar: false,
                    max_nodes: 4000,
                    max_radius: 24,
                    goal_tolerance: 1,
                    hazard_profile: profile,
                  )
                  Nav::Executor.navigate_to(bot, goal, trace, walk_opts, deadline: deadline)
                end
              elsif Time.instant < deadline
                goal = Nav::BlockPos.new(active_src.x, active_src.y, active_src.z)
                opts = Nav::PathOptions.new(
                  allow_dig: true,
                  allow_bridge: true,
                  allow_pillar: false,
                  max_nodes: 12000,
                  max_radius: 48,
                  goal_tolerance: 3,
                  hazard_profile: profile,
                )
                Nav::Executor.navigate_to(bot, goal, trace, opts, deadline: deadline)
              end

              attempted, cur_inv, cur_blk, ok_result = try_collect_from_source(bot, active_src, clean, filled_item, attempts, deadline)
              if attempted
                inv_changed = cur_inv
                block_changed = cur_blk
              end
              return ok_result if ok_result

              failed_sources.add(Nav::BlockPos.new(active_src.x, active_src.y, active_src.z))
              failure_reason = if attempted
                                 "use_failed"
                               elsif (active_src.centered_3d - bot.eyes).length <= 4.5
                                 "no_los"
                               elsif approach_status == :no_path && (active_src.centered_3d - bot.location).length > 6.0
                                 "no_path"
                               else
                                 "no_stand"
                               end
              next
            end

            stands.first(3).each do |stand|
              break if attempts >= 3 || !bot.connected? || bot.dead? || Time.instant >= deadline
              attempts += 1
              Safety.check_and_react(bot, trace)
              break unless bot.connected? && !bot.dead? && Time.instant < deadline

              goal = Nav::BlockPos.new(stand.x, stand.y, stand.z)
              walk_opts = Nav::PathOptions.new(
                allow_dig: false,
                allow_bridge: false,
                allow_pillar: false,
                max_nodes: 4000,
                max_radius: 48,
                goal_tolerance: 1,
                hazard_profile: profile,
              )
              nav_ok = Nav::Executor.navigate_to(bot, goal, trace, walk_opts, deadline: deadline)
              unless nav_ok || Time.instant >= deadline
                dig_opts = Nav::PathOptions.new(
                  allow_dig: true,
                  allow_bridge: true,
                  allow_pillar: false,
                  max_nodes: 12000,
                  max_radius: 48,
                  goal_tolerance: 1,
                  hazard_profile: profile,
                )
                nav_ok = Nav::Executor.navigate_to(bot, goal, trace, dig_opts, deadline: deadline)
              end

              attempted, cur_inv, cur_blk, ok_result = try_collect_from_source(bot, active_src, clean, filled_item, attempts, deadline)
              if attempted
                inv_changed = cur_inv
                block_changed = cur_blk
              end
              return ok_result if ok_result

              failure_reason = if attempted
                                 "use_failed"
                               elsif (active_src.centered_3d - bot.eyes).length <= 4.5
                                 "no_los"
                               elsif !nav_ok
                                 "no_path"
                               else
                                 "out_of_reach"
                               end
            end

            failed_sources.add(Nav::BlockPos.new(active_src.x, active_src.y, active_src.z))
          end

          failure_reason = "timeout" if Time.instant >= deadline
          final_dist = (target_pos.centered_3d - bot.location).length.round(1)

          details = {
            "fluid"         => JSON::Any.new(clean),
            "attempts"      => JSON::Any.new(attempts.to_i64),
            "inv_changed"   => JSON::Any.new(inv_changed),
            "block_changed" => JSON::Any.new(block_changed),
            "reason"        => JSON::Any.new(failure_reason),
            "distance"      => JSON::Any.new(final_dist),
            "pos"           => JSON::Any.new({
              "x" => JSON::Any.new(target_pos.x.to_i64),
              "y" => JSON::Any.new(target_pos.y.to_i64),
              "z" => JSON::Any.new(target_pos.z.to_i64),
            }),
          }
          ToolExecution.new(false, "Failed to collect #{filled_item} after #{attempts} attempt(s) (reason=#{failure_reason}, dist=#{final_dist}, inv_changed=#{inv_changed}, block_changed=#{block_changed})", details)
        end

        def self.approach_source(
          bot,
          src : Rosegold::Vec3i,
          deadline : Time::Instant,
          trace : Telemetry::Trace?,
        ) : Symbol
          src_center = src.centered_3d
          to = Nav::BlockPos.new(src.x, src.y, src.z)
          profile = Nav::Hazards.profile(bot.world.name)
          stall_legs = 0

          while bot.connected? && !bot.dead?
            return :timeout if Time.instant >= deadline

            dist_before = (src_center - bot.location).length
            return :ok if dist_before <= 6.0

            Safety.check_and_react(bot, trace)
            return :no_path unless bot.connected? && !bot.dead?
            return :timeout if Time.instant >= deadline

            loc = bot.location
            dist_before = (src_center - loc).length
            return :ok if dist_before <= 6.0

            feet_vec = loc.block
            from = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
            world = Nav::RosegoldWorldView.new(bot)

            full_span = Math.max((to.x - from.x).abs, Math.max((to.y - from.y).abs, (to.z - from.z).abs))
            full_opts = Nav::PathOptions.new(
              allow_dig: true,
              allow_bridge: true,
              allow_pillar: false,
              max_nodes: 24000,
              max_radius: Math.max(64, full_span + 16),
              goal_tolerance: 3,
              hazard_profile: profile,
            )

            if path = Nav::AStar.find_path(world, from, to, full_opts)
              Nav::Executor.follow(bot, path, trace, to, full_opts, deadline: deadline)
            else
              wp = approach_waypoint(from, to, max_leg: 16, max_drop: 8)
              if wp != to
                leg_span = Math.max((wp.x - from.x).abs, Math.max((wp.y - from.y).abs, (wp.z - from.z).abs))
                leg_opts = Nav::PathOptions.new(
                  allow_dig: true,
                  allow_bridge: true,
                  allow_pillar: false,
                  max_nodes: 12000,
                  max_radius: Math.max(24, leg_span + 8),
                  goal_tolerance: 3,
                  hazard_profile: profile,
                )
                Nav::Executor.navigate_to(bot, wp, trace, leg_opts, deadline: deadline)
              end
            end

            return :no_path unless bot.connected? && !bot.dead?
            return :timeout if Time.instant >= deadline
            dist_after = (src_center - bot.location).length
            return :ok if dist_after <= 6.0

            if dist_before - dist_after < 1.0
              stall_legs += 1
              if stall_legs >= 4
                # Last resort: try to dig directly toward the source.
                if dig_toward_source(bot, src, trace, deadline) && bot.connected? && !bot.dead?
                  dist_after_dig = (src_center - bot.location).length
                  return :ok if dist_after_dig <= 6.0
                end
                return Time.instant >= deadline ? :timeout : :no_path
              end
            else
              stall_legs = 0
            end
          end

          :no_path
        end

        def self.place(
          bot,
          fluid : String,
          target : Nav::BlockPos,
          against : Rosegold::Vec3i,
          face : BlockFace,
          trace : Telemetry::Trace? = nil,
        ) : Bool
          clean = fluid.lchop("minecraft:").downcase
          filled_item = "#{clean}_bucket"
          target_vec = Rosegold::Vec3i.new(target.x, target.y, target.z)

          3.times do
            break unless bot.connected? && !bot.dead?
            Safety.check_and_react(bot, trace)
            against_blk = bot.block_at(against)
            return false if against_blk.nil? || Nav::WorldView.non_solid_block?(against_blk.name)
            return false if bot.inventory.count(filled_item) <= 0
            return false unless bot.inventory.pick(filled_item)

            filled_before = bot.inventory.count(filled_item)
            empty_before = bot.inventory.count("bucket")

            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.place_block_against(against, face)

            inv_ok = false
            6.times do
              break unless bot.connected?
              bot.wait_tick
              if bot.inventory.count(filled_item) < filled_before && bot.inventory.count("bucket") > empty_before
                inv_ok = true
                break
              end
            end

            blk_name = bot.block_at(target_vec).try(&.name.lchop("minecraft:"))
            block_ok = blk_name == clean || blk_name == "obsidian" || blk_name == "cobblestone" || blk_name == "stone"
            return true if inv_ok && block_ok
          end

          false
        end

        def self.pickup(
          bot,
          fluid : String,
          pos : Nav::BlockPos,
          trace : Telemetry::Trace? = nil,
        ) : Bool
          clean = fluid.lchop("minecraft:").downcase
          filled_item = "#{clean}_bucket"
          vec = Rosegold::Vec3i.new(pos.x, pos.y, pos.z)

          3.times do
            break unless bot.connected? && !bot.dead?
            Safety.check_and_react(bot, trace)
            return false if bot.inventory.count("bucket") <= 0
            return false unless bot.inventory.pick("bucket")

            empty_before = bot.inventory.count("bucket")
            filled_before = bot.inventory.count(filled_item)

            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.use_hand(vec.centered_3d, :main_hand)

            6.times do
              break unless bot.connected?
              bot.wait_tick
              if bot.inventory.count("bucket") < empty_before && bot.inventory.count(filled_item) > filled_before
                return true
              end
            end
          end

          false
        end

        # Dig horizontally (or diagonally) toward a source block, stopping one
        # block before the source itself.  Returns true when at least one block
        # was removed and the source is now reachable.  Complements the
        # vertical-only `dig_shaft_to_expose`.
        private def self.dig_toward_source(
          bot,
          src : Rosegold::Vec3i,
          trace : Telemetry::Trace?,
          deadline : Time::Instant,
        ) : Bool
          return false if Time.instant >= deadline
          return true if dig_shaft_to_expose(bot, src, trace, deadline)
          return false if Time.instant >= deadline

          feet = bot.location.block
          dx = src.x - feet.x
          dy = src.y - feet.y
          dz = src.z - feet.z
          horiz = Math.sqrt((dx * dx + dz * dz).to_f64)

          # Only try horizontal when source is nearby and roughly at same level.
          return false if horiz < 1.0 || horiz > 5.0
          return false if dy.abs > 3

          # Pick primary step direction (largest horizontal delta).
          step_x, step_z = if dx.abs >= dz.abs
                             {dx.sign, 0}
                           else
                             {0, dz.sign}
                           end
          return false if step_x == 0 && step_z == 0

          # Number of blocks to dig (stop 1 before the source column).
          max_steps = Math.max(dx.abs, dz.abs) - 1
          max_steps = max_steps.clamp(0, 4)
          return false if max_steps == 0

          dig_y = src.y # dig at source level so we end up with LOS
          dug = 0

          max_steps.times do |i|
            break if !bot.connected? || bot.dead? || Time.instant >= deadline
            bx = feet.x + step_x * (i + 1)
            bz = feet.z + step_z * (i + 1)

            [{bx, dig_y + 1, bz}, {bx, dig_y, bz}].each do |(cx, cy, cz)|
              break if !bot.connected? || bot.dead? || Time.instant >= deadline
              vec = Rosegold::Vec3i.new(cx, cy, cz)
              next if vec == src
              blk = bot.block_at(vec)
              next unless blk
              name = blk.name.lchop("minecraft:")
              next if Nav::WorldView.non_solid_block?(name)
              next if name == "lava" || name == "flowing_lava"

              InventoryMgr.equip_best_tool(bot, blk.name)
              bot.look_at(vec.centered_3d)
              est = begin
                bot.estimated_break_ticks(blk.name)
              rescue
                80
              end
              begin
                bot.start_digging
                (est + 25).times do
                  break if !bot.connected? || Time.instant >= deadline
                  bot.wait_tick
                  chk = bot.block_at(vec)
                  break if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
                end
              ensure
                bot.stop_digging if bot.connected?
              end
              dug += 1
            end

            break if !bot.connected? || bot.dead? || Time.instant >= deadline

            # Step into the newly cleared space.
            move_dur = Nav::Executor.step_max_duration(deadline, 6.seconds)
            break if move_dur <= Time::Span.zero
            break unless Nav::Executor.bounded_move_to(
              bot,
              Rosegold::Vec3d.new(bx + 0.5, dig_y.to_f64, bz + 0.5),
              stuck_timeout_ticks: 25,
              max_duration: move_dur,
            )
          end

          dug > 0
        end

        # Check if bot has clear line-of-sight to a block (no solid blocks in
        # the way).
        private def self.has_line_of_sight?(bot, target : Rosegold::Vec3i) : Bool
          eyes = bot.eyes
          world = Nav::RosegoldWorldView.new(bot)
          blocking_blocks_on_ray(
            world,
            eyes.x,
            eyes.y,
            eyes.z,
            Nav::BlockPos.new(target.x, target.y, target.z),
          ).empty?
        end

        # Clear solid blocks obstructing line-of-sight from the bot's eyes to
        # the fluid source block, skipping any block supporting the bot's feet,
        # unbreakable/hazard blocks, or blocks with lava directly above them.
        private def self.clear_line_of_sight(
          bot,
          src : Rosegold::Vec3i,
          trace : Telemetry::Trace?,
          deadline : Time::Instant,
        ) : Bool
          return false if Time.instant >= deadline
          world = Nav::RosegoldWorldView.new(bot)
          eyes = bot.eyes
          target = Nav::BlockPos.new(src.x, src.y, src.z)
          blockers = blocking_blocks_on_ray(world, eyes.x, eyes.y, eyes.z, target)
          return true if blockers.empty?

          feet = bot.location.block
          dug = 0

          blockers.each do |bpos|
            break if dug >= 6 || !bot.connected? || bot.dead? || Time.instant >= deadline
            next if bpos.x == feet.x && bpos.z == feet.z && bpos.y <= feet.y - 1

            vec = Rosegold::Vec3i.new(bpos.x, bpos.y, bpos.z)
            blk = bot.block_at(vec)
            next unless blk
            name = blk.name.lchop("minecraft:")
            next if Nav::WorldView.non_solid_block?(name)
            next unless Nav::Hazards.breakable?(name)

            above_name = world.block_name(bpos.x, bpos.y + 1, bpos.z).try(&.lchop("minecraft:"))
            next if above_name == "lava" || above_name == "flowing_lava"

            InventoryMgr.equip_best_tool(bot, blk.name)
            bot.look_at(vec.centered_3d)
            est = begin
              bot.estimated_break_ticks(blk.name)
            rescue
              80
            end
            begin
              bot.start_digging
              (est + 25).times do
                break if !bot.connected? || Time.instant >= deadline
                bot.wait_tick
                chk = bot.block_at(vec)
                break if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
              end
            ensure
              bot.stop_digging if bot.connected?
            end
            dug += 1
          end

          has_line_of_sight?(bot, src)
        end

        # Dig a 1-wide shaft from the bot down towards the lava source, creating
        # a clear line-of-sight.  Returns true when a path was opened, false if
        # it could not finish (timeout, lost tool, etc.).
        private def self.dig_shaft_to_expose(
          bot,
          src : Rosegold::Vec3i,
          trace : Telemetry::Trace?,
          deadline : Time::Instant,
        ) : Bool
          return false if Time.instant >= deadline
          feet = bot.location.block
          # Only dig straight down when the source is roughly below the bot.
          return false if (src.x - feet.x).abs > 1 || (src.z - feet.z).abs > 1
          target_y = src.y + 1 # stop one above the lava
          y = feet.y - 1       # start below current feet
          world = Nav::RosegoldWorldView.new(bot)
          dug = 0
          while y >= target_y && bot.connected? && !bot.dead? && dug < 12 && Time.instant < deadline
            pos = Rosegold::Vec3i.new(feet.x, y, feet.z)

            # Safety: check the column beneath the block we are about to dig.
            # If it is lava (or air over lava), breaking the current block
            # would drop the bot into the lava pool.  Stop early so the bot
            # stays on solid ground with line-of-sight to the source.
            break if lava_beneath_column?(world, feet.x, y, feet.z)

            blk = bot.block_at(pos)
            if blk
              name = blk.name.lchop("minecraft:")
              unless Nav::WorldView.non_solid_block?(name)
                InventoryMgr.equip_best_tool(bot, blk.name)
                bot.look_at(pos.centered_3d)
                est = begin
                  bot.estimated_break_ticks(blk.name)
                rescue
                  80
                end
                begin
                  bot.start_digging
                  (est + 25).times do
                    break if !bot.connected? || Time.instant >= deadline
                    bot.wait_tick
                    chk = bot.block_at(pos)
                    break if chk.nil? || Nav::WorldView.non_solid_block?(chk.name)
                  end
                ensure
                  bot.stop_digging if bot.connected?
                end
                dug += 1
              end
            end
            y -= 1
          end
          dug > 0
        end

        private def self.try_collect_from_source(
          bot,
          src : Rosegold::Vec3i,
          clean : String,
          filled_item : String,
          attempts : Int32,
          deadline : Time::Instant,
        ) : {Bool, Bool, Bool, ToolExecution?}
          return {false, false, false, nil} if Time.instant >= deadline
          return {false, false, false, nil} unless (src.centered_3d - bot.eyes).length <= 4.5
          return {false, false, false, nil} if bot.inventory.count("bucket") <= 0

          # If no line-of-sight, clear blocking blocks along the ray first;
          # only fall back to digging a vertical shaft if LOS is still blocked.
          unless has_line_of_sight?(bot, src)
            clear_line_of_sight(bot, src, nil, deadline)
            return {false, false, false, nil} if Time.instant >= deadline
            unless has_line_of_sight?(bot, src)
              dig_shaft_to_expose(bot, src, nil, deadline)
            end
            return {false, false, false, nil} if Time.instant >= deadline
            # Re-check: still no LOS means we can't collect from here.
            return {false, false, false, nil} unless has_line_of_sight?(bot, src)
          end

          return {false, false, false, nil} unless bot.inventory.pick("bucket")

          buckets_before = bot.inventory.count("bucket")
          filled_before = bot.inventory.count(filled_item)

          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.use_hand(src.centered_3d, :main_hand)

          inv_changed = false
          8.times do
            break if !bot.connected? || Time.instant >= deadline
            bot.wait_tick
            if bot.inventory.count("bucket") < buckets_before && bot.inventory.count(filled_item) > filled_before
              inv_changed = true
              break
            end
          end

          block_changed = if snap = bot.block_at(src)
                            !source_block?(snap.name, snap.properties, clean)
                          else
                            true
                          end

          if inv_changed && (block_changed || clean == "water")
            details = {
              "fluid"         => JSON::Any.new(clean),
              "attempts"      => JSON::Any.new(attempts.to_i64),
              "inv_changed"   => JSON::Any.new(inv_changed),
              "block_changed" => JSON::Any.new(block_changed),
              "pos"           => JSON::Any.new({
                "x" => JSON::Any.new(src.x.to_i64),
                "y" => JSON::Any.new(src.y.to_i64),
                "z" => JSON::Any.new(src.z.to_i64),
              }),
            }
            return {true, inv_changed, block_changed, ToolExecution.new(true, "Collected #{filled_item} from (#{src.x}, #{src.y}, #{src.z}) in #{attempts} attempt(s)", details)}
          end

          {true, inv_changed, block_changed, nil}
        end

        private def self.stand_positions_around(bot, source : Rosegold::Vec3i) : Array(Rosegold::Vec3i)
          positions = [] of Rosegold::Vec3i
          SHORE_STAND_OFFSETS.each do |dx, dy, dz|
            cand = source.plus(dx, dy, dz)
            floor = bot.block_at(cand.down).try(&.name)
            feet = bot.block_at(cand).try(&.name)
            head = bot.block_at(cand.up).try(&.name)
            next unless floor && feet && head
            next if Nav::Hazards.hazard?(floor) || Nav::Hazards.hazard?(feet) || Nav::Hazards.hazard?(head)
            next if Nav::WorldView.non_solid_block?(floor)
            next unless Nav::WorldView.non_solid_block?(feet) && Nav::WorldView.non_solid_block?(head)
            positions << cand
          end
          world = Nav::RosegoldWorldView.new(bot)
          target = Nav::BlockPos.new(source.x, source.y, source.z)
          bot_loc = bot.location
          positions.sort_by do |cand|
            blockers = blocking_blocks_on_ray(world, cand.x + 0.5, cand.y + 1.62, cand.z + 0.5, target)
            dx = (cand.x + 0.5) - bot_loc.x
            dy = cand.y.to_f64 - bot_loc.y
            dz = (cand.z + 0.5) - bot_loc.z
            dist_sq = dx * dx + dy * dy + dz * dz
            {blockers.size, dist_sq}
          end
        end
      {% end %}
    end
  end
end
