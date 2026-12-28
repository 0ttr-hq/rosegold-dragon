require "./world_view"
require "./hazards"
require "./astar"
require "../telemetry/trace"
require "../skills/safety"
require "../skills/inventory_mgr"

module RosegoldDragon
  module Nav
    module Executor
      MAX_REPLANS = 2

      def self.step_max_duration(
        deadline : Time::Instant?,
        default : Time::Span = 8.seconds,
      ) : Time::Span
        return default unless deadline
        remaining = deadline - Time.instant
        return Time::Span.zero if remaining <= Time::Span.zero
        remaining < default ? remaining : default
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.bounded_move_to(
          bot,
          target : Rosegold::Vec3d,
          stuck_timeout_ticks : Int32 = 35,
          max_duration : Time::Span = 8.seconds,
        ) : Bool
          return false if max_duration <= Time::Span.zero
          return false unless bot.connected? && !bot.dead?

          done = Atomic(Bool).new(false)
          timed_out = Atomic(Bool).new(false)
          limit = Time.instant + max_duration

          spawn do
            until done.get
              if Time.instant >= limit || !bot.connected? || bot.dead?
                timed_out.set(true)
                begin
                  bot.stop_moving
                rescue
                  # Ignore disconnect/race errors during watchdog abort.
                end
                break
              end
              remaining = limit - Time.instant
              slice = remaining < 200.milliseconds ? remaining : 200.milliseconds
              sleep(slice) if slice > Time::Span.zero
            end
          end

          begin
            bot.move_to(target, stuck_timeout_ticks: stuck_timeout_ticks)
            !!(!timed_out.get && bot.connected? && !bot.dead?)
          rescue Rosegold::Physics::MovementStuck
            false
          ensure
            done.set(true)
          end
        end
      {% end %}

      def self.navigate_to(
        bot,
        goal : BlockPos,
        trace : Telemetry::Trace? = nil,
        options : PathOptions = PathOptions.new,
        deadline : Time::Instant? = nil,
      ) : Bool
        effective_deadline = deadline || (Time.instant + 60.seconds)
        return false if Time.instant >= effective_deadline

        world = RosegoldWorldView.new(bot)
        feet_vec = bot.location.block
        start = BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
        return true if start.manhattan(goal) <= options.goal_tolerance

        effective_opts = options
        if effective_opts.hazard_profile.nil?
          effective_opts.hazard_profile = Hazards.profile(bot.world.name)
        end

        path = AStar.find_path(world, start, goal, effective_opts)
        return false unless path

        follow(bot, path, trace, goal, effective_opts, replan_depth: 0, deadline: effective_deadline)
      end

      def self.follow(
        bot,
        path : Array(Step),
        trace : Telemetry::Trace?,
        goal : BlockPos,
        options : PathOptions = PathOptions.new,
        replan_depth : Int32 = 0,
        deadline : Time::Instant? = nil,
      ) : Bool
        return true if path.empty?

        path.each do |step|
          return false if deadline && Time.instant >= deadline
          return false unless bot.connected?
          return false if bot.dead?

          interrupt = Skills::Safety.check_and_react(bot, trace)
          if interrupt != Skills::Safety::InterruptKind::None
            return false if deadline && Time.instant >= deadline
            if replan_depth < MAX_REPLANS
              return replan_and_follow(bot, trace, goal, options, replan_depth + 1, deadline: deadline)
            end
            return false
          end

          step_ok = begin
            execute_step(bot, step, options, deadline: deadline)
          rescue Rosegold::Physics::MovementStuck
            false
          end
          unless step_ok
            return false if deadline && Time.instant >= deadline
            return false unless bot.connected? && !bot.dead?
            clear_obstructing_leaves(bot)
            nudge_unstuck(bot, deadline: deadline)
            return false if deadline && Time.instant >= deadline
            if replan_depth < MAX_REPLANS
              return replan_and_follow(bot, trace, goal, options, replan_depth + 1, deadline: deadline)
            end
            return false
          end
        end

        feet = bot.location.block
        current = BlockPos.new(feet.x, feet.y, feet.z)
        current.manhattan(goal) <= Math.max(options.goal_tolerance + 1, 2)
      end

      private def self.replan_and_follow(
        bot,
        trace : Telemetry::Trace?,
        goal : BlockPos,
        options : PathOptions,
        next_depth : Int32,
        deadline : Time::Instant? = nil,
      ) : Bool
        return false if deadline && Time.instant >= deadline
        return false unless bot.connected? && !bot.dead?
        world = RosegoldWorldView.new(bot)
        feet_vec = bot.location.block
        new_start = BlockPos.new(feet_vec.x, feet_vec.y, feet_vec.z)
        return true if new_start.manhattan(goal) <= options.goal_tolerance

        new_path = AStar.find_path(world, new_start, goal, options)
        return false unless new_path

        follow(bot, new_path, trace, goal, options, replan_depth: next_depth, deadline: deadline)
      end

      private def self.execute_step(
        bot,
        step : Step,
        options : PathOptions = PathOptions.new,
        deadline : Time::Instant? = nil,
      ) : Bool
        max_dur = step_max_duration(deadline, 8.seconds)
        return false if max_dur <= Time::Span.zero

        target_vec = Rosegold::Vec3d.new(step.pos.x + 0.5, step.pos.y.to_f64, step.pos.z + 0.5)
        in_nether_profile = options.hazard_profile.try(&.dimension) == "the_nether"

        case step.move
        when MoveKind::DigThrough
          step.dig_positions.each do |dpos|
            return false if deadline && Time.instant >= deadline
            vec = Rosegold::Vec3i.new(dpos.x, dpos.y, dpos.z)
            blk = bot.block_at(vec)
            next unless blk && !WorldView.non_solid_block?(blk.name)
            Skills::InventoryMgr.equip_best_tool(bot, blk.name)
            mine_block_confirmed(bot, vec, blk.name)
          end
          move_dur = step_max_duration(deadline, 8.seconds)
          return false if move_dur <= Time::Span.zero
          stepping_up = step.pos.y > bot.location.block.y
          bot.start_jump if stepping_up
          begin
            bounded_move_to(bot, target_vec, stuck_timeout_ticks: 35, max_duration: move_dur)
          ensure
            bot.stop_jump if stepping_up && bot.connected?
          end
        when MoveKind::Bridge
          if in_nether_profile
            bot.sneak(true)
          end
          begin
            if ppos = step.place_pos
              picked = if in_nether_profile
                         Skills::InventoryMgr.pick_cobblestone_or_scaffold(bot, cobble_only: true)
                       else
                         Skills::InventoryMgr.pick_disposable_scaffold(bot, reserve_cobble: options.reserve_cobblestone)
                       end
              if picked
                if support = find_placement_support(bot, ppos)
                  against, face = support
                  bot.stop_digging
                  bot.wait_tick if bot.connected?
                  bot.place_block_against(against, face)
                  bot.wait_ticks(2) if bot.connected?
                end
              end
            end
            move_dur = step_max_duration(deadline, 8.seconds)
            return false if move_dur <= Time::Span.zero
            bounded_move_to(bot, target_vec, stuck_timeout_ticks: 35, max_duration: move_dur)
          ensure
            bot.sneak(false) if in_nether_profile && bot.connected?
          end
        when MoveKind::Pillar
          if ppos = step.place_pos
            picked = if in_nether_profile
                       Skills::InventoryMgr.pick_scaffold_block(bot)
                     else
                       Skills::InventoryMgr.pick_disposable_scaffold(bot, reserve_cobble: options.reserve_cobblestone)
                     end
            if picked
              center = Rosegold::Vec3d.new(ppos.x + 0.5, bot.location.y, ppos.z + 0.5)
              move_dur = step_max_duration(deadline, 5.seconds)
              return false if move_dur <= Time::Span.zero
              return false unless bounded_move_to(bot, center, stuck_timeout_ticks: 20, max_duration: move_dur)
              bot.stop_digging
              bot.look_at(Rosegold::Vec3d.new(ppos.x + 0.5, ppos.y.to_f64 - 0.1, ppos.z + 0.5))
              bot.start_jump
              bot.wait_ticks(4) if bot.connected?
              bot.place_block_against(Rosegold::Vec3i.new(ppos.x, ppos.y - 1, ppos.z), BlockFace::Top)
              bot.wait_ticks(4) if bot.connected?
              bot.stop_jump
            end
          end
          true
        when MoveKind::Swim
          bot.start_jump
          begin
            bounded_move_to(bot, target_vec, stuck_timeout_ticks: 40, max_duration: max_dur)
          ensure
            bot.stop_jump if bot.connected?
          end
        when MoveKind::StepUp, MoveKind::Jump
          bot.start_jump
          begin
            bounded_move_to(bot, target_vec, stuck_timeout_ticks: 35, max_duration: max_dur)
          ensure
            bot.stop_jump if bot.connected?
          end
        when MoveKind::Walk, MoveKind::Drop
          bounded_move_to(bot, target_vec, stuck_timeout_ticks: 35, max_duration: max_dur)
        else
          true
        end
      end

      def self.find_placement_support(bot, target : BlockPos) : {Rosegold::Vec3i, BlockFace}?
        candidates = [
          {0, -1, 0, BlockFace::Top},
          {-1, 0, 0, BlockFace::East},
          {1, 0, 0, BlockFace::West},
          {0, 0, -1, BlockFace::South},
          {0, 0, 1, BlockFace::North},
          {0, 1, 0, BlockFace::Bottom},
        ]
        candidates.each do |dx, dy, dz, face|
          vec = Rosegold::Vec3i.new(target.x + dx, target.y + dy, target.z + dz)
          blk = bot.block_at(vec)
          next unless blk
          next if WorldView.non_solid_block?(blk.name)
          return {vec, face}
        end
        nil
      end

      private def self.mine_block_confirmed(bot, target : Rosegold::Vec3i, expected_name : String) : Bool
        current = bot.block_at(target)
        return true if current.nil? || current.name == "air" || current.name != expected_name

        bot.look_at(target.centered_3d)
        est_ticks = begin
          bot.estimated_break_ticks(expected_name)
        rescue
          80
        end
        max_ticks = est_ticks + 25
        broken = false

        begin
          bot.start_digging
          max_ticks.times do
            break unless bot.connected?
            bot.wait_tick
            check = bot.block_at(target)
            if check.nil? || check.name == "air" || check.name != expected_name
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

      private def self.clear_obstructing_leaves(bot) : Nil
        feet = bot.location.block
        offsets = [
          {0, 1, 0}, {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1},
          {1, 1, 0}, {-1, 1, 0}, {0, 1, 1}, {0, 1, -1},
        ]
        offsets.each do |dx, dy, dz|
          pos = feet.plus(dx, dy, dz)
          blk = bot.block_at(pos)
          next unless blk && blk.name.ends_with?("_leaves")
          mine_block_confirmed(bot, pos, blk.name)
        end
      end

      private def self.nudge_unstuck(bot, deadline : Time::Instant? = nil) : Nil
        move_dur = step_max_duration(deadline, 3.seconds)
        return if move_dur <= Time::Span.zero
        bot.start_jump
        bot.wait_ticks(4) if bot.connected?
        loc = bot.location
        yaw_rad = (bot.yaw.to_f64 + 90.0) * Math::PI / 180.0
        side = Rosegold::Vec3d.new(loc.x - Math.sin(yaw_rad) * 1.5, loc.y, loc.z + Math.cos(yaw_rad) * 1.5)
        begin
          unless bounded_move_to(bot, side, stuck_timeout_ticks: 15, max_duration: move_dur)
            bot.wait_ticks(4) if bot.connected? && (!deadline || Time.instant < deadline)
          end
        ensure
          bot.stop_jump if bot.connected?
        end
      end
    end
  end
end
