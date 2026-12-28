require "../tool_execution"
require "../nav/world_view"
require "../nav/hazards"
require "../nav/astar"
require "../nav/executor"
require "../telemetry/trace"
require "../brain/memory"
require "./inventory_mgr"
require "./safety"
require "./fluids"

module RosegoldDragon
  module Skills
    module Portal
      enum StepKind
        BuildBacking
        PlaceFrame
        ClearInterior
        LightPortal
      end

      struct PlanStep
        getter kind : StepKind
        getter pos : Nav::BlockPos
        getter backing_pos : Nav::BlockPos?
        getter water_pos : Nav::BlockPos?

        def initialize(
          @kind : StepKind,
          @pos : Nav::BlockPos,
          @backing_pos : Nav::BlockPos? = nil,
          @water_pos : Nav::BlockPos? = nil,
        )
        end
      end

      struct PortalPlan
        getter anchor : Nav::BlockPos
        getter facing : Symbol
        getter frame_cells : Array(Nav::BlockPos)
        getter interior_cells : Array(Nav::BlockPos)
        getter backing_cells : Array(Nav::BlockPos)
        getter steps : Array(PlanStep)
        getter light_target : Nav::BlockPos

        def initialize(
          @anchor : Nav::BlockPos,
          @facing : Symbol,
          @frame_cells : Array(Nav::BlockPos),
          @interior_cells : Array(Nav::BlockPos),
          @backing_cells : Array(Nav::BlockPos),
          @steps : Array(PlanStep),
          @light_target : Nav::BlockPos,
        )
        end
      end

      # Local frame order: bottom row, left column bottom to top, right column bottom to top, top row.
      FRAME_UV = [
        {1, 0}, {2, 0},
        {0, 1}, {0, 2}, {0, 3},
        {3, 1}, {3, 2}, {3, 3},
        {1, 4}, {2, 4},
      ]

      INTERIOR_UV = [
        {1, 1}, {2, 1},
        {1, 2}, {2, 2},
        {1, 3}, {2, 3},
      ]

      STALE_LAVA_REASONS = Set{"no_path", "timeout", "out_of_reach", "no_los", "no_stand"}

      def self.basis_for(facing : Symbol) : {Tuple(Int32, Int32), Tuple(Int32, Int32)}
        case facing
        when :north
          # Right is +X, behind is +Z.
          { {1, 0}, {0, 1} }
        when :south
          # Right is -X, behind is -Z.
          { {-1, 0}, {0, -1} }
        when :east
          # Right is +Z, behind is -X.
          { {0, 1}, {-1, 0} }
        when :west
          # Right is -Z, behind is +X.
          { {0, -1}, {1, 0} }
        else
          { {1, 0}, {0, 1} }
        end
      end

      def self.plan(
        world : Nav::WorldView,
        anchor : Nav::BlockPos,
        facing : Symbol = :north,
      ) : PortalPlan
        right, back = basis_for(facing)
        rx, rz = right
        bx, bz = back

        pos_at = ->(u : Int32, v : Int32, depth : Int32) do
          Nav::BlockPos.new(anchor.x + u * rx + depth * bx, anchor.y + v, anchor.z + u * rz + depth * bz)
        end

        frame_cells = FRAME_UV.map { |u, v| pos_at.call(u, v, 0) }
        interior_cells = INTERIOR_UV.map { |u, v| pos_at.call(u, v, 0) }
        backing_cells = [] of Nav::BlockPos
        (0..4).each do |v|
          (0..3).each do |u|
            backing_cells << pos_at.call(u, v, 1)
          end
        end

        steps = [] of PlanStep

        backing_cells.each do |bpos|
          steps << PlanStep.new(StepKind::BuildBacking, bpos) unless world.solid?(bpos)
        end

        FRAME_UV.each_with_index do |(u, v), idx|
          fpos = frame_cells[idx]
          blk = world.block_name(fpos).try(&.lchop("minecraft:"))
          next if blk == "obsidian"

          water_u = u <= 1 ? u + 1 : u - 1
          water_pos = pos_at.call(water_u, v + 1, 0)
          backing_pos = pos_at.call(u, v, 1)
          steps << PlanStep.new(StepKind::PlaceFrame, fpos, backing_pos: backing_pos, water_pos: water_pos)
        end

        interior_cells.each do |ipos|
          steps << PlanStep.new(StepKind::ClearInterior, ipos) unless world.passable?(ipos)
        end

        light_target = frame_cells[0]
        steps << PlanStep.new(StepKind::LightPortal, light_target)

        PortalPlan.new(
          anchor: anchor,
          facing: facing,
          frame_cells: frame_cells,
          interior_cells: interior_cells,
          backing_cells: backing_cells,
          steps: steps,
          light_target: light_target,
        )
      end

      def self.choose_method(
        inv : Hash(String, Int32),
        nearby_obsidian_count : Int32,
        has_lava_source : Bool,
        requested : String = "auto",
      ) : Symbol?
        req = requested.downcase
        return :repair if req == "repair"
        return :mine if req == "mine"
        return :cast if req == "cast"

        return :repair if nearby_obsidian_count >= 4
        return :mine if inv.fetch("diamond_pickaxe", 0) > 0 && inv.fetch("obsidian", 0) >= 10
        has_bucket = inv.fetch("bucket", 0) > 0 || inv.fetch("water_bucket", 0) > 0 || inv.fetch("lava_bucket", 0) > 0
        return :cast if has_bucket && has_lava_source
        nil
      end

      def self.cast_bucket_plan(
        empty_buckets : Int32,
        water_buckets : Int32,
        lava_buckets : Int32,
      ) : Symbol
        return :ready if lava_buckets > 0
        return :collect_lava if empty_buckets > 0
        return :dump_water_first if water_buckets > 0
        :no_bucket
      end

      def self.extract_failed_source_pos(details : Hash(String, JSON::Any)) : Nav::BlockPos?
        pos_any = details["target"]? || details["pos"]?
        return nil unless pos_any
        h = pos_any.as_h?
        return nil unless h
        x = h["x"]?.try(&.as_i?)
        y = h["y"]?.try(&.as_i?)
        z = h["z"]?.try(&.as_i?)
        return nil unless x && y && z
        Nav::BlockPos.new(x, y, z)
      end

      def self.cast_repairable_failure?(reason : String) : Bool
        reason == "cast_made_cobblestone" || reason == "cast_made_stone"
      end

      def self.find_cast_site(
        world : Nav::WorldView,
        lava_pos : Nav::BlockPos,
        radius : Int32 = 12,
      ) : {Nav::BlockPos, Symbol}?
        checked = 0
        # Search at multiple y levels around the lava: caves may have floors
        # at different heights than the lava source itself.
        y_offsets = [0, 1, 2, -1, 3, -2, 4, -3, -4, 5, 6, 7, 8]
        y_offsets.each do |dy|
          y = lava_pos.y + dy
          (-radius..radius).each do |dx|
            (-radius..radius).each do |dz|
              checked += 1
              Fiber.yield if (checked & 255) == 0
              next if dx.abs + dz.abs < 3
              cand = Nav::BlockPos.new(lava_pos.x + dx, y, lava_pos.z + dz)
              [:north, :east].each do |facing|
                right, _back = basis_for(facing)
                rx, rz = right
                ok = (0..3).all? do |u|
                  floor = Nav::BlockPos.new(cand.x + u * rx, cand.y - 1, cand.z + u * rz)
                  next false unless world.solid?(floor) && !Nav::Hazards.hazard?(world.block_name(floor))
                  (0..4).all? do |v|
                    cell = Nav::BlockPos.new(cand.x + u * rx, cand.y + v, cand.z + u * rz)
                    world.passable?(cell) && !Nav::Hazards.hazard?(world.block_name(cell))
                  end
                end
                return {cand, facing} if ok
              end
            end
          end
        end
        nil
      end

      def self.cast_stand_positions(
        world : Nav::WorldView,
        cell : Nav::BlockPos,
        facing : Symbol,
      ) : Array(Nav::BlockPos)
        right, back = basis_for(facing)
        rx, rz = right
        bx, bz = back
        fx = -bx
        fz = -bz

        scored = [] of {Nav::BlockPos, Int32, Int32, Float64}
        [1, 2, 3].each do |front_dist|
          [0, -1, 1, -2, 2].each do |du|
            [0, -1, -2, -3, 1].each do |dy|
              cand = Nav::BlockPos.new(
                cell.x + front_dist * fx + du * rx,
                cell.y + dy,
                cell.z + front_dist * fz + du * rz,
              )
              head = cand.plus(0, 1, 0)
              next if cand == cell || head == cell

              floor = cand.plus(0, -1, 0)
              next unless world.solid?(floor) && !Nav::Hazards.hazard?(world.block_name(floor))
              next unless world.passable?(cand) && !Nav::Hazards.hazard?(world.block_name(cand))
              next unless world.passable?(head) && !Nav::Hazards.hazard?(world.block_name(head))

              ex = cand.x + 0.5
              ey = cand.y + 1.62
              ez = cand.z + 0.5
              dx = (cell.x + 0.5) - ex
              dy_eye = (cell.y + 0.5) - ey
              dz = (cell.z + 0.5) - ez
              dist_sq = dx * dx + dy_eye * dy_eye + dz * dz
              next if dist_sq > 4.2 * 4.2

              blockers = Fluids.blocking_blocks_on_ray(world, ex, ey, ez, cell).size
              scored << {cand, blockers, (cand.y - cell.y).abs, dist_sq}
            end
          end
        end

        scored.sort_by! { |entry| {entry[1], entry[2], entry[3]} }
        scored.map(&.[0])
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.build(
          bot,
          method : String = "auto",
          memory : Brain::Memory? = nil,
          trace : Telemetry::Trace? = nil,
          max_time_s : Int32 = 180,
        ) : ToolExecution
          deadline = Time.instant + max_time_s.seconds
          Safety.check_and_react(bot, trace)

          # Reuse existing lit portal if visible.
          if existing = bot.find_block("nether_portal", radius: 32)
            memory.try &.set("home_portal", bot.world.name, existing.position.x, existing.position.y, existing.position.z)
            return ToolExecution.new(true, "Lit nether_portal already present at (#{existing.position.x}, #{existing.position.y}, #{existing.position.z})", {
              "method"     => JSON::Any.new("existing"),
              "cells_done" => JSON::Any.new(10_i64),
              "portal_lit" => JSON::Any.new(true),
            })
          end

          inv = InventoryMgr.snapshot_inventory(bot)
          nearby_obs = bot.find_blocks("obsidian", radius: 32, limit: 16)
          Fiber.yield
          lava_sources = Fluids.find_source_blocks(bot, "lava", radius: 48, limit: 8)
          Fiber.yield

          # When we know about a lava pool from memory but can't see it from
          # here, navigate to the waypoint and re-scan.  This handles the common
          # case where mine_ore found lava underground but we're now on the
          # surface.
          if lava_sources.empty? && memory
            if wp = memory.get("lava_pool")
              if wp.dimension == bot.world.name.lchop("minecraft:")
                wp_vec = Rosegold::Vec3i.new(wp.x, wp.y, wp.z)
                dist = (wp_vec.centered_3d - bot.location).length
                if dist > 6.0
                  if bot.inventory.count("water_bucket") <= 0 &&
                     bot.inventory.count("bucket") > 0 &&
                     nearby_obs.size < 4 &&
                     inv.fetch("obsidian", 0) < 10
                    surface_water = Fluids.find_source_blocks(bot, "water", radius: 48, limit: 8)
                    unless surface_water.empty?
                      water_budget_s = (deadline - Time.instant).total_seconds.to_i32.clamp(10, 45)
                      Fluids.collect(bot, "water", trace: trace, memory: memory, max_radius: 48, max_time_s: water_budget_s)
                      inv = InventoryMgr.snapshot_inventory(bot)
                      dist = (wp_vec.centered_3d - bot.location).length
                    end
                  end
                  if bot.connected? && !bot.dead? && Time.instant < deadline && dist > 6.0
                    profile = Nav::Hazards.profile(bot.world.name)
                    goal = Nav::BlockPos.new(wp.x, wp.y, wp.z)
                    nav_opts = Nav::PathOptions.new(
                      allow_dig: true,
                      allow_bridge: true,
                      allow_pillar: false,
                      max_nodes: 24000,
                      max_radius: Math.max(64, dist.to_i + 16),
                      goal_tolerance: 3,
                      hazard_profile: profile,
                    )
                    Nav::Executor.navigate_to(bot, goal, trace, nav_opts, deadline: deadline)
                    # If we're still far, try the multi-leg approach used by Fluids.
                    if bot.connected? && !bot.dead? && Time.instant < deadline && (wp_vec.centered_3d - bot.location).length > 8.0
                      cap_deadline = Time.instant + 120.seconds
                      approach_deadline = deadline < cap_deadline ? deadline : cap_deadline
                      Fluids.approach_source(bot, wp_vec, approach_deadline, trace)
                    end
                    Fiber.yield
                    lava_sources = Fluids.find_source_blocks(bot, "lava", radius: 48, limit: 8)
                  end
                end
              end
            end
          end

          has_lava = !lava_sources.empty? || (memory.try(&.has?("lava_pool")) == true)

          chosen = choose_method(inv, nearby_obs.size, has_lava, method)
          unless chosen
            return ToolExecution.new(false, "Cannot build portal: no valid method (obsidian=#{nearby_obs.size}, has_lava=#{has_lava})", {
              "method" => JSON::Any.new(method),
            })
          end

          empty_buckets = bot.inventory.count("bucket")
          water_buckets = bot.inventory.count("water_bucket")
          lava_buckets = bot.inventory.count("lava_bucket")
          total_buckets = empty_buckets + water_buckets + lava_buckets

          if chosen == :cast && water_buckets <= 0
            if total_buckets <= 1
              if Fluids.find_source_blocks(bot, "water", radius: 48, limit: 8).empty?
                return ToolExecution.new(false, "Cannot cast portal: no water source block found within 48 blocks", {
                  "method" => JSON::Any.new("cast"),
                  "reason" => JSON::Any.new("no_water"),
                })
              end
            else
              water_exec = Fluids.collect(bot, "water", trace: trace, memory: memory, max_radius: 48, max_time_s: 45)
              unless water_exec.ok
                return ToolExecution.new(false, "Cannot cast portal: #{water_exec.summary}", {
                  "method" => JSON::Any.new("cast"),
                })
              end
            end
          end

          world = Nav::RosegoldWorldView.new(bot)
          anchor_and_facing = if chosen == :repair && !nearby_obs.empty?
                                base = nearby_obs.first.position
                                {Nav::BlockPos.new(base.x - 1, base.y, base.z), :north}
                              elsif !lava_sources.empty?
                                lv = lava_sources.first
                                memory.try &.set("lava_pool", bot.world.name, lv.x, lv.y, lv.z)
                                find_cast_site(world, Nav::BlockPos.new(lv.x, lv.y, lv.z)) || {fallback_anchor(bot), :north}
                              else
                                {fallback_anchor(bot), :north}
                              end

          anchor, facing = anchor_and_facing
          portal_plan = plan(world, anchor, facing)

          # Navigate to the portal site before building, especially important
          # when the site is underground near lava.
          anchor_vec = Rosegold::Vec3i.new(anchor.x, anchor.y, anchor.z)
          if (anchor_vec.centered_3d - bot.location).length > 8.0
            profile = Nav::Hazards.profile(bot.world.name)
            nav_goal = Nav::BlockPos.new(anchor.x, anchor.y, anchor.z)
            nav_opts = Nav::PathOptions.new(
              allow_dig: true,
              allow_bridge: true,
              allow_pillar: false,
              max_nodes: 12000,
              max_radius: 64,
              goal_tolerance: 4,
              hazard_profile: profile,
            )
            Nav::Executor.navigate_to(bot, nav_goal, trace, nav_opts, deadline: deadline)
          end

          # 1. Build backing wall.
          _right, back = basis_for(facing)
          bx, bz = back
          portal_plan.steps.each do |step|
            break unless step.kind == StepKind::BuildBacking
            break if !bot.connected? || bot.dead? || Time.instant >= deadline
            Safety.check_and_react(bot, trace)
            vec = Rosegold::Vec3i.new(step.pos.x, step.pos.y, step.pos.z)
            if (vec.centered_3d - bot.eyes).length > 4.2
              nav_opts = Nav::PathOptions.new(
                allow_dig: false,
                allow_bridge: true,
                allow_pillar: true,
                goal_tolerance: 2,
              )
              Nav::Executor.navigate_to(bot, step.pos.plus(-bx * 2, 0, -bz * 2), trace, nav_opts, deadline: deadline)
              break if !bot.connected? || bot.dead? || Time.instant >= deadline
            end
            place_solid_at(bot, step.pos)
          end

          # 2. Build/cast each frame cell with per-cell confirmation, persistent
          # lava-source blacklist, and in-place cobble/stone repair retry.
          frame_done = portal_plan.frame_cells.count do |cell|
            bot.block_at(Rosegold::Vec3i.new(cell.x, cell.y, cell.z)).try(&.name.lchop("minecraft:")) == "obsidian"
          end
          failed_lava_sources = Set(Nav::BlockPos).new

          portal_plan.steps.each do |step|
            next unless step.kind == StepKind::PlaceFrame
            if !bot.connected? || bot.dead? || Time.instant >= deadline
              abort_reason = Time.instant >= deadline ? "timeout" : "disconnected"
              summary = "cells_done=#{frame_done}/10, failed_cell=#{step.pos}, reason=#{abort_reason}"
              return ToolExecution.new(false, summary, {
                "method"      => JSON::Any.new(chosen.to_s),
                "cells_done"  => JSON::Any.new(frame_done.to_i64),
                "failed_cell" => JSON::Any.new(step.pos.to_s),
                "reason"      => JSON::Any.new(abort_reason),
              })
            end
            Safety.check_and_react(bot, trace)

            cell_ok = false
            last_reason = "unknown"
            attempts_left = 3
            repaired_in_place = false
            while attempts_left > 0
              break if !bot.connected? || bot.dead? || Time.instant >= deadline
              attempts_left -= 1
              if chosen == :mine && bot.inventory.count("obsidian") > 0
                cell_ok = place_block_named(bot, step.pos, "obsidian")
                last_reason = "place_obsidian_failed" unless cell_ok
              else
                cell_ok, last_reason = cast_frame_cell(bot, step, facing, memory, trace, deadline, failed_lava_sources)
                if !cell_ok && cast_repairable_failure?(last_reason)
                  clear_block_at(bot, step.pos)
                  if wp = step.water_pos
                    Fluids.pickup(bot, "water", wp, trace: trace) if bot.inventory.count("bucket") > 0
                  end
                  if !repaired_in_place
                    repaired_in_place = true
                    attempts_left = Math.max(attempts_left, 1)
                    next
                  else
                    break
                  end
                end
              end
              break if cell_ok
            end

            if cell_ok
              frame_done += 1
            else
              if last_reason.starts_with?("lava_collect_failed:")
                sub_reason = last_reason.lchop("lava_collect_failed:")
                memory.try(&.delete("lava_pool")) if STALE_LAVA_REASONS.includes?(sub_reason)
              end
              summary = "cells_done=#{frame_done}/10, failed_cell=#{step.pos}, reason=#{last_reason}"
              return ToolExecution.new(false, summary, {
                "method"      => JSON::Any.new(chosen.to_s),
                "cells_done"  => JSON::Any.new(frame_done.to_i64),
                "failed_cell" => JSON::Any.new(step.pos.to_s),
                "reason"      => JSON::Any.new(last_reason),
              })
            end
          end

          # 3. Clear 2x3 interior and confirm all 6 cells are passable.
          portal_plan.interior_cells.each do |ipos|
            break if !bot.connected? || bot.dead? || Time.instant >= deadline
            clear_block_at(bot, ipos)
          end

          # 4. Light the portal.
          lit = light(bot, portal_plan, trace: trace, deadline: deadline)
          if lit
            center = portal_plan.interior_cells.first
            memory.try &.set("home_portal", bot.world.name, center.x, center.y, center.z)
          end

          details = {
            "method"     => JSON::Any.new(chosen.to_s),
            "cells_done" => JSON::Any.new(frame_done.to_i64),
            "portal_lit" => JSON::Any.new(lit),
          }
          summary = lit ? "Built and lit portal (#{chosen}, cells_done=#{frame_done}/10) at #{portal_plan.light_target}" : "Portal frame complete (#{frame_done}/10) but lighting failed"
          ToolExecution.new(lit, summary, details)
        end

        def self.light(bot, portal_plan : PortalPlan, trace : Telemetry::Trace? = nil, deadline : Time::Instant? = nil) : Bool
          return false unless bot.connected? && !bot.dead?
          return false if bot.inventory.count("flint_and_steel") <= 0

          portal_plan.interior_cells.each do |ipos|
            clear_block_at(bot, ipos)
            blk = bot.block_at(Rosegold::Vec3i.new(ipos.x, ipos.y, ipos.z))
            return false if blk && !Nav::WorldView.non_solid_block?(blk.name)
          end

          bottom_cells = portal_plan.frame_cells[0, 2]
          bottom_cells.each do |bcell|
            bvec = Rosegold::Vec3i.new(bcell.x, bcell.y, bcell.z)
            next unless bot.block_at(bvec).try(&.name.lchop("minecraft:")) == "obsidian"

            if (bvec.centered_3d - bot.eyes).length > 4.2
              opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 2)
              Nav::Executor.navigate_to(bot, bcell.plus(0, 1, 0), trace, opts, deadline: deadline)
            end

            next unless bot.inventory.pick("flint_and_steel")
            bot.stop_digging
            bot.wait_tick if bot.connected?
            bot.place_block_against(bvec, BlockFace::Top)
            bot.wait_ticks(4) if bot.connected?

            portal_plan.interior_cells.each do |ipos|
              if bot.block_at(Rosegold::Vec3i.new(ipos.x, ipos.y, ipos.z)).try(&.name.lchop("minecraft:")) == "nether_portal"
                return true
              end
            end
          end

          false
        end

        def self.enter(
          bot,
          memory : Brain::Memory? = nil,
          trace : Telemetry::Trace? = nil,
          max_time_s : Int32 = 90,
        ) : ToolExecution
          start_dim = bot.world.name.lchop("minecraft:")
          portal_snap = bot.find_block("nether_portal", radius: 32)
          target_pos = if portal_snap
                         Nav::BlockPos.new(portal_snap.position.x, portal_snap.position.y, portal_snap.position.z)
                       elsif wp = memory.try(&.get("home_portal"))
                         Nav::BlockPos.new(wp.x, wp.y, wp.z)
                       else
                         return ToolExecution.new(false, "No nether_portal block or home_portal waypoint found")
                       end

          deadline = Time.instant + max_time_s.seconds
          changed = false
          waited_ticks = 0

          2.times do |attempt|
            break if !bot.connected? || bot.dead? || Time.instant >= deadline
            opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: false, allow_pillar: false, goal_tolerance: 0)
            Nav::Executor.navigate_to(bot, target_pos, trace, opts, deadline: deadline)
            bot.stop_moving

            200.times do
              break if !bot.connected? || bot.dead? || Time.instant >= deadline
              bot.wait_tick
              waited_ticks += 1
              if bot.world.name.lchop("minecraft:") != start_dim
                changed = true
                break
              end
            end
            break if changed

            # Step out and try again after 200 ticks without a dimension change.
            if attempt == 0 && bot.connected?
              out_pos = Rosegold::Vec3d.new(target_pos.x + 2.5, target_pos.y.to_f64, target_pos.z + 0.5)
              unless Nav::Executor.bounded_move_to(bot, out_pos, stuck_timeout_ticks: 20, max_duration: 4.seconds)
                bot.wait_ticks(5) if bot.connected?
              end
            end
          end

          unless changed
            return ToolExecution.new(false, "Dimension did not change after #{waited_ticks} ticks in portal", {
              "start_dimension" => JSON::Any.new(start_dim),
              "dimension"       => JSON::Any.new(bot.world.name.lchop("minecraft:")),
              "waited_ticks"    => JSON::Any.new(waited_ticks.to_i64),
            })
          end

          # Wait for spawn readiness and chunks to settle.
          settle = 0
          until bot.spawned? || settle >= 100 || !bot.connected?
            bot.wait_tick
            settle += 1
          end
          bot.wait_ticks(40) if bot.connected?

          new_dim = bot.world.name.lchop("minecraft:")
          loc = bot.location.block
          if new_dim == "the_nether"
            memory.try &.set("nether_portal", bot.world.name, loc.x, loc.y, loc.z)
            build_nether_arrival_pad(bot)
            # Step 3 blocks clear of the portal block when safe.
            [{3, 0}, {-3, 0}, {0, 3}, {0, -3}].each do |dx, dz|
              cand = loc.plus(dx, 0, dz)
              floor = bot.block_at(cand.down).try(&.name)
              feet = bot.block_at(cand).try(&.name)
              head = bot.block_at(cand.up).try(&.name)
              next unless floor && feet && head
              next if Nav::Hazards.hazard?(floor) || Nav::Hazards.hazard?(feet) || Nav::Hazards.hazard?(head)
              next if Nav::WorldView.non_solid_block?(floor)
              next unless Nav::WorldView.non_solid_block?(feet) && Nav::WorldView.non_solid_block?(head)
              break if Nav::Executor.bounded_move_to(bot, cand.centered_floor, stuck_timeout_ticks: 20, max_duration: 4.seconds)
            end
          end

          details = {
            "start_dimension" => JSON::Any.new(start_dim),
            "dimension"       => JSON::Any.new(new_dim),
            "waited_ticks"    => JSON::Any.new(waited_ticks.to_i64),
          }
          ToolExecution.new(true, "Entered portal from #{start_dim} to #{new_dim} (#{waited_ticks} ticks)", details)
        end

        private def self.fallback_anchor(bot) : Nav::BlockPos
          feet = bot.location.block
          Nav::BlockPos.new(feet.x + 2, feet.y, feet.z + 2)
        end

        private def self.cast_frame_cell(
          bot,
          step : PlanStep,
          facing : Symbol,
          memory : Brain::Memory?,
          trace : Telemetry::Trace?,
          deadline : Time::Instant,
          failed_lava_sources : Set(Nav::BlockPos) = Set(Nav::BlockPos).new,
        ) : {Bool, String}
          return {false, "timeout"} if Time.instant >= deadline

          cell_vec = Rosegold::Vec3i.new(step.pos.x, step.pos.y, step.pos.z)
          current = bot.block_at(cell_vec).try(&.name.lchop("minecraft:"))
          return {true, "already_obsidian"} if current == "obsidian"

          # Clear accidental cobblestone or stone from a bad cast.
          if current && (current == "cobblestone" || current == "stone")
            clear_block_at(bot, step.pos)
          end

          plan_action = cast_bucket_plan(
            bot.inventory.count("bucket"),
            bot.inventory.count("water_bucket"),
            bot.inventory.count("lava_bucket"),
          )
          case plan_action
          when :no_bucket
            return {false, "no_bucket"}
          when :dump_water_first
            unless dump_water_safely(bot, step.pos, trace)
              return {false, "water_dump_failed"}
            end
            return {false, "timeout"} if Time.instant >= deadline
            lava_budget_s = (deadline - Time.instant).total_seconds.to_i32.clamp(10, 60)
            lava_exec = Fluids.collect(bot, "lava", trace: trace, memory: memory, max_radius: 48, max_time_s: lava_budget_s, exclude: failed_lava_sources)
            unless lava_exec.ok
              reason = lava_exec.details["reason"]?.try(&.as_s?) || "unknown"
              if failed_pos = extract_failed_source_pos(lava_exec.details)
                failed_lava_sources.add(failed_pos)
              elsif STALE_LAVA_REASONS.includes?(reason)
                memory.try(&.delete("lava_pool"))
              end
              return {false, "lava_collect_failed:#{reason}"}
            end
          when :collect_lava
            return {false, "timeout"} if Time.instant >= deadline
            lava_budget_s = (deadline - Time.instant).total_seconds.to_i32.clamp(10, 60)
            lava_exec = Fluids.collect(bot, "lava", trace: trace, memory: memory, max_radius: 48, max_time_s: lava_budget_s, exclude: failed_lava_sources)
            unless lava_exec.ok
              reason = lava_exec.details["reason"]?.try(&.as_s?) || "unknown"
              if failed_pos = extract_failed_source_pos(lava_exec.details)
                failed_lava_sources.add(failed_pos)
              elsif STALE_LAVA_REASONS.includes?(reason)
                memory.try(&.delete("lava_pool"))
              end
              return {false, "lava_collect_failed:#{reason}"}
            end
          when :ready
            # Already holding a lava bucket.
          end

          _right, back = basis_for(facing)
          bx, bz = back
          world = Nav::RosegoldWorldView.new(bot)
          stands = cast_stand_positions(world, step.pos, facing)

          feet_vec = bot.location.block
          feet_pos = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
          eyes = bot.eyes
          on_front_side = (feet_pos.x - step.pos.x) * (-bx) + (feet_pos.z - step.pos.z) * (-bz) >= 1
          already_positioned = on_front_side &&
                               feet_pos != step.pos &&
                               feet_pos.plus(0, 1, 0) != step.pos &&
                               (cell_vec.centered_3d - eyes).length <= 4.0 &&
                               Fluids.blocking_blocks_on_ray(world, eyes.x, eyes.y, eyes.z, step.pos).empty?

          unless already_positioned
            if !stands.empty?
              target_stand = stands.first
              opts0 = Nav::PathOptions.new(allow_dig: false, allow_bridge: true, allow_pillar: true, goal_tolerance: 0)
              nav_ok = Nav::Executor.navigate_to(bot, target_stand, trace, opts0, deadline: deadline)
              unless nav_ok || !bot.connected? || bot.dead? || Time.instant >= deadline
                opts1 = Nav::PathOptions.new(allow_dig: false, allow_bridge: true, allow_pillar: true, goal_tolerance: 1)
                Nav::Executor.navigate_to(bot, target_stand, trace, opts1, deadline: deadline)
              end
            else
              front_fallback = step.pos.plus(-bx * 2, 0, -bz * 2)
              opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: true, allow_pillar: true, goal_tolerance: 2)
              Nav::Executor.navigate_to(bot, front_fallback, trace, opts, deadline: deadline)
            end
          end

          return {false, "timeout"} if Time.instant >= deadline
          return {false, "disconnected"} unless bot.connected? && !bot.dead?

          cell_blk = bot.block_at(cell_vec)
          if cell_blk && !Nav::WorldView.non_solid_block?(cell_blk.name) && cell_blk.name.lchop("minecraft:") != "obsidian"
            clear_block_at(bot, step.pos)
          end

          backing = step.backing_pos || step.pos.plus(bx, 0, bz)
          bvec = Rosegold::Vec3i.new(backing.x, backing.y, backing.z)
          face = face_toward(bvec, cell_vec)
          place_solid_at(bot, backing)
          b_blk = bot.block_at(bvec)
          if b_blk.nil? || Nav::WorldView.non_solid_block?(b_blk.name)
            place_solid_at(bot, backing.plus(0, -1, 0))
            place_solid_at(bot, backing)
            b_blk = bot.block_at(bvec)
          end

          bvec_solid = !!(b_blk && !Nav::WorldView.non_solid_block?(b_blk.name) && !Nav::Hazards.hazard?(b_blk.name))
          lava_placed = if bvec_solid
                          Fluids.place(bot, "lava", step.pos, bvec, face, trace: trace)
                        else
                          false
                        end

          unless lava_placed
            if support = Nav::Executor.find_placement_support(bot, step.pos)
              sup_against, sup_face = support
              if sup_against != bvec || sup_face != face
                lava_placed = Fluids.place(bot, "lava", step.pos, sup_against, sup_face, trace: trace)
              end
            end
          end

          unless lava_placed
            return {false, "lava_place_failed"}
          end

          if bot.inventory.count("water_bucket") <= 0
            return {false, "timeout"} if Time.instant >= deadline
            water_budget_s = (deadline - Time.instant).total_seconds.to_i32.clamp(10, 45)
            water_exec = Fluids.collect(bot, "water", trace: trace, memory: memory, max_radius: 48, max_time_s: water_budget_s)
            return {false, "water_collect_failed"} unless water_exec.ok
          end

          wpos = step.water_pos || step.pos.plus(0, 1, 0)
          wpos_vec = Rosegold::Vec3i.new(wpos.x, wpos.y, wpos.z)
          if (wpos_vec.centered_3d - bot.eyes).length > 4.2 && Time.instant < deadline
            w_stand = stands.first? || step.pos.plus(-bx * 2, 0, -bz * 2)
            w_opts = Nav::PathOptions.new(allow_dig: false, allow_bridge: true, allow_pillar: true, goal_tolerance: 1)
            Nav::Executor.navigate_to(bot, w_stand, trace, w_opts, deadline: deadline)
          end
          w_back = wpos.plus(bx, 0, bz)
          w_back_vec = Rosegold::Vec3i.new(w_back.x, w_back.y, w_back.z)
          w_back_face = face_toward(w_back_vec, wpos_vec)
          place_solid_at(bot, w_back)

          w_back_blk = bot.block_at(w_back_vec)
          w_back_solid = !!(w_back_blk && !Nav::WorldView.non_solid_block?(w_back_blk.name))
          water_placed = if w_back_solid
                           Fluids.place(bot, "water", wpos, w_back_vec, w_back_face, trace: trace)
                         else
                           false
                         end

          unless water_placed
            if support = Nav::Executor.find_placement_support(bot, wpos)
              sup_against, sup_face = support
              if sup_against != w_back_vec || sup_face != w_back_face
                water_placed = Fluids.place(bot, "water", wpos, sup_against, sup_face, trace: trace)
              end
            end
          end

          unless water_placed
            w_below = wpos.plus(0, -1, 0)
            w_below_vec = Rosegold::Vec3i.new(w_below.x, w_below.y, w_below.z)
            w_below_blk = bot.block_at(w_below_vec)
            if w_below_blk && !Nav::WorldView.non_solid_block?(w_below_blk.name)
              Fluids.place(bot, "water", wpos, w_below_vec, BlockFace::Top, trace: trace)
            end
          end

          bot.wait_ticks(8) if bot.connected?

          after = bot.block_at(cell_vec).try(&.name.lchop("minecraft:"))
          Fluids.pickup(bot, "water", wpos, trace: trace)

          if after == "obsidian"
            {true, "ok"}
          elsif after == "cobblestone" || after == "stone"
            clear_block_at(bot, step.pos)
            {false, "cast_made_#{after}"}
          else
            {false, "unexpected_block_#{after || "nil"}"}
          end
        end

        private def self.dump_water_safely(
          bot,
          avoid_cell : Nav::BlockPos,
          trace : Telemetry::Trace?,
        ) : Bool
          feet_vec = bot.location.block
          feet = Nav::BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
          head = feet.plus(0, 1, 0)
          avoid_above = avoid_cell.plus(0, 1, 0)

          offsets = [
            {2, 0, 0}, {-2, 0, 0}, {0, 0, 2}, {0, 0, -2},
            {2, 0, 1}, {-2, 0, 1}, {2, 0, -1}, {-2, 0, -1},
            {1, 0, 2}, {-1, 0, 2}, {1, 0, -2}, {-1, 0, -2},
            {1, 0, 1}, {-1, 0, 1}, {1, 0, -1}, {-1, 0, -1},
            {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
            {2, -1, 0}, {-2, -1, 0}, {0, -1, 2}, {0, -1, -2},
            {1, -1, 0}, {-1, -1, 0}, {0, -1, 1}, {0, -1, -1},
            {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
          ]

          candidates = [] of Nav::BlockPos
          offsets.each do |dx, dy, dz|
            cand = feet.plus(dx, dy, dz)
            next if cand == avoid_cell || cand == avoid_above || cand == feet || cand == head
            cand_vec = Rosegold::Vec3i.new(cand.x, cand.y, cand.z)
            next unless (cand_vec.centered_3d - bot.eyes).length <= 4.5
            floor = bot.block_at(cand_vec.down).try(&.name)
            blk = bot.block_at(cand_vec).try(&.name)
            next unless floor && blk
            next if Nav::Hazards.hazard?(floor) || Nav::Hazards.hazard?(blk)
            next if Nav::WorldView.non_solid_block?(floor)
            next unless Nav::WorldView.non_solid_block?(blk)
            candidates << cand
          end

          # Prefer spots well clear of the portal cell (>= 3 blocks away) and dry air blocks first.
          ordered = candidates.sort_by do |cand|
            dist = cand.manhattan(avoid_cell)
            near_portal = dist < 2 ? 2 : (dist < 3 ? 1 : 0)
            blk_name = bot.block_at(Rosegold::Vec3i.new(cand.x, cand.y, cand.z)).try(&.name)
            is_water = blk_name && Nav::WorldView.water_block?(blk_name) ? 1 : 0
            {near_portal, is_water, -dist}
          end

          ordered.each do |cand|
            against = Rosegold::Vec3i.new(cand.x, cand.y - 1, cand.z)
            return true if Fluids.place(bot, "water", cand, against, BlockFace::Top, trace: trace)
            return true if bot.inventory.count("bucket") > 0
          end

          false
        end

        private def self.face_toward(from : Rosegold::Vec3i, to : Rosegold::Vec3i) : BlockFace
          dx = to.x - from.x
          dy = to.y - from.y
          dz = to.z - from.z
          return BlockFace::East if dx > 0
          return BlockFace::West if dx < 0
          return BlockFace::Top if dy > 0
          return BlockFace::Bottom if dy < 0
          return BlockFace::South if dz > 0
          BlockFace::North
        end

        private def self.place_solid_at(bot, target : Nav::BlockPos) : Bool
          vec = Rosegold::Vec3i.new(target.x, target.y, target.z)
          cur = bot.block_at(vec)
          return true if cur && !Nav::WorldView.non_solid_block?(cur.name)
          return false unless InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true) || InventoryMgr.pick_scaffold_block(bot)
          support = Nav::Executor.find_placement_support(bot, target)
          return false unless support
          against, face = support
          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.place_block_against(against, face)
          bot.wait_ticks(3) if bot.connected?
          chk = bot.block_at(vec)
          !!(chk && !Nav::WorldView.non_solid_block?(chk.name))
        end

        private def self.place_block_named(bot, target : Nav::BlockPos, block_name : String) : Bool
          vec = Rosegold::Vec3i.new(target.x, target.y, target.z)
          return true if bot.block_at(vec).try(&.name.lchop("minecraft:")) == block_name
          return false unless bot.inventory.pick(block_name)
          support = Nav::Executor.find_placement_support(bot, target)
          return false unless support
          against, face = support
          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.place_block_against(against, face)
          bot.wait_ticks(3) if bot.connected?
          bot.block_at(vec).try(&.name.lchop("minecraft:")) == block_name
        end

        private def self.clear_block_at(bot, target : Nav::BlockPos) : Nil
          vec = Rosegold::Vec3i.new(target.x, target.y, target.z)
          blk = bot.block_at(vec)
          return if blk.nil? || Nav::WorldView.non_solid_block?(blk.name)
          InventoryMgr.equip_best_tool(bot, blk.name)
          bot.look_at(vec.centered_3d)
          est = begin
            bot.estimated_break_ticks(blk.name)
          rescue
            60
          end
          begin
            bot.start_digging
            (est + 20).times do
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

        private def self.build_nether_arrival_pad(bot) : Nil
          feet = bot.location.block
          (-1..1).each do |dx|
            (-1..1).each do |dz|
              pad_pos = Nav::BlockPos.new(feet.x + dx, feet.y - 1, feet.z + dz)
              place_solid_at(bot, pad_pos)
            end
          end

          # Build a 2-high cobblestone wall on any open drop side of the 3x3 pad.
          [{2, 0}, {-2, 0}, {0, 2}, {0, -2}].each do |dx, dz|
            drop_below = bot.block_at(feet.plus(dx, -1, dz)).try(&.name)
            if drop_below.nil? || Nav::WorldView.non_solid_block?(drop_below) || Nav::Hazards.hazard?(drop_below)
              wx = feet.x + (dx == 0 ? 0 : (dx > 0 ? 1 : -1))
              wz = feet.z + (dz == 0 ? 0 : (dz > 0 ? 1 : -1))
              place_solid_at(bot, Nav::BlockPos.new(wx, feet.y, wz))
              place_solid_at(bot, Nav::BlockPos.new(wx, feet.y + 1, wz))
            end
          end
        end
      {% end %}
    end
  end
end
