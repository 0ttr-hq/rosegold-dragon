require "./world_view"
require "./hazards"

module RosegoldDragon
  module Nav
    enum MoveKind
      Walk
      Jump
      StepUp
      Drop
      DigThrough
      Bridge
      Pillar
      Swim
    end

    struct Step
      getter pos : BlockPos
      getter move : MoveKind
      getter dig_positions : Array(BlockPos)
      getter place_pos : BlockPos?
      getter cost : Float64

      def initialize(
        @pos : BlockPos,
        @move : MoveKind,
        @dig_positions : Array(BlockPos) = [] of BlockPos,
        @place_pos : BlockPos? = nil,
        @cost : Float64 = 1.0,
      )
      end
    end

    struct PathOptions
      property allow_dig : Bool
      property allow_bridge : Bool
      property allow_pillar : Bool
      property max_nodes : Int32
      property max_radius : Int32
      property goal_tolerance : Int32
      property hazard_profile : Hazards::Profile?
      property reserve_cobblestone : Int32
      property max_water_depth : Int32?

      def initialize(
        @allow_dig : Bool = true,
        @allow_bridge : Bool = true,
        @allow_pillar : Bool = true,
        @max_nodes : Int32 = 4000,
        @max_radius : Int32 = 48,
        @goal_tolerance : Int32 = 1,
        @hazard_profile : Hazards::Profile? = nil,
        @reserve_cobblestone : Int32 = 0,
        @max_water_depth : Int32? = nil,
      )
      end
    end

    private struct HeapEntry
      getter f : Float64
      getter seq : Int32
      getter pos : BlockPos

      def initialize(@f : Float64, @seq : Int32, @pos : BlockPos)
      end

      def <(other : HeapEntry) : Bool
        @f < other.f || (@f == other.f && @seq < other.seq)
      end
    end

    private class BinaryMinHeap
      def initialize
        @data = [] of HeapEntry
      end

      def empty? : Bool
        @data.empty?
      end

      def push(entry : HeapEntry) : Nil
        @data << entry
        sift_up(@data.size - 1)
      end

      def pop : HeapEntry
        top = @data[0]
        last = @data.pop
        unless @data.empty?
          @data[0] = last
          sift_down(0)
        end
        top
      end

      private def sift_up(idx : Int32) : Nil
        while idx > 0
          parent = (idx - 1) // 2
          break unless @data[idx] < @data[parent]
          @data.swap(idx, parent)
          idx = parent
        end
      end

      private def sift_down(idx : Int32) : Nil
        size = @data.size
        loop do
          left = idx * 2 + 1
          right = left + 1
          smallest = idx

          smallest = left if left < size && @data[left] < @data[smallest]
          smallest = right if right < size && @data[right] < @data[smallest]
          break if smallest == idx

          @data.swap(idx, smallest)
          idx = smallest
        end
      end
    end

    module AStar
      CARDINAL       = [{1, 0}, {-1, 0}, {0, 1}, {0, -1}]
      DIAGONAL       = [{1, 1}, {1, -1}, {-1, 1}, {-1, -1}]
      MAX_WATER_DROP = 24

      def self.find_path(
        world : WorldView,
        start : BlockPos,
        goal : BlockPos,
        options : PathOptions = PathOptions.new,
      ) : Array(Step)?
        return [] of Step if reached_goal?(start, goal, options.goal_tolerance) && !world.water?(start.plus(0, 1, 0))

        open = BinaryMinHeap.new
        g_score = Hash(BlockPos, Float64).new
        came_from = Hash(BlockPos, {BlockPos, Step}).new
        closed = Set(BlockPos).new

        seq = 0
        g_score[start] = 0.0
        open.push(HeapEntry.new(heuristic(start, goal), seq, start))

        expanded = 0

        until open.empty?
          current_entry = open.pop
          cur = current_entry.pos
          next if closed.includes?(cur)
          closed.add(cur)

          if reached_goal?(cur, goal, options.goal_tolerance) && !world.water?(cur.plus(0, 1, 0))
            return reconstruct_path(came_from, start, cur)
          end

          expanded += 1
          Fiber.yield if (expanded & 255) == 0
          break if expanded >= options.max_nodes

          cur_g = g_score[cur]
          placed_under = came_from[cur]?.try(&.[1].place_pos) == cur.plus(0, -1, 0)

          each_neighbor(world, cur, start, options, placed_under) do |step|
            nxt = step.pos
            next if closed.includes?(nxt)

            tentative_g = cur_g + step.cost
            if prev_g = g_score[nxt]?
              next if tentative_g >= prev_g
            end

            g_score[nxt] = tentative_g
            came_from[nxt] = {cur, step}
            seq += 1
            open.push(HeapEntry.new(tentative_g + heuristic(nxt, goal), seq, nxt))
          end
        end

        nil
      end

      private def self.reached_goal?(pos : BlockPos, goal : BlockPos, tolerance : Int32) : Bool
        pos.manhattan(goal) <= tolerance
      end

      private def self.heuristic(a : BlockPos, b : BlockPos) : Float64
        dx = (a.x - b.x).abs.to_f64
        dy = (a.y - b.y).abs.to_f64
        dz = (a.z - b.z).abs.to_f64
        # Octile horizontal distance + vertical distance (admissible & tighter than Manhattan)
        h_min = Math.min(dx, dz)
        h_max = Math.max(dx, dz)
        (h_max - h_min) + h_min * 1.41421356 + dy * 1.2
      end

      private def self.within_radius?(pos : BlockPos, origin : BlockPos, radius : Int32) : Bool
        (pos.x - origin.x).abs <= radius &&
          (pos.z - origin.z).abs <= radius &&
          (pos.y - origin.y).abs <= radius
      end

      private def self.clearance_ok?(world : WorldView, feet : BlockPos) : Bool
        return false if Hazards.void?(world, feet.y)
        return false if feet.y + 1 > world.max_y

        f_name = world.block_name(feet)
        h_name = world.block_name(feet.x, feet.y + 1, feet.z)
        return false unless f_name && h_name
        return false if Hazards.hazard?(f_name) || Hazards.hazard?(h_name)

        world.passable?(feet) && world.passable?(feet.x, feet.y + 1, feet.z)
      end

      private def self.safe_stand_on?(world : WorldView, floor : BlockPos) : Bool
        return false if floor.y < world.min_y || floor.y > world.max_y
        name = world.block_name(floor)
        return false unless name
        return false if Hazards.hazard?(name)
        world.solid?(floor)
      end

      private def self.safe_headroom?(world : WorldView, pos : BlockPos) : Bool
        return false if pos.y > world.max_y
        name = world.block_name(pos)
        return false unless name
        return false if Hazards.hazard?(name)
        world.passable?(pos)
      end

      private def self.has_solid_neighbor?(world : WorldView, pos : BlockPos) : Bool
        [
          {1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}, {0, -1, 0}, {0, 1, 0},
        ].any? { |dx, dy, dz| safe_stand_on?(world, pos.plus(dx, dy, dz)) }
      end

      private def self.move_cost(
        world : WorldView,
        target : BlockPos,
        base_cost : Float64,
        options : PathOptions,
      ) : Float64
        profile = options.hazard_profile
        mult = profile ? Hazards.step_cost_multiplier(world, target, profile) : 1.0
        adj = Hazards.adjacent_penalty(world, target.x, target.y, target.z, profile)
        base_cost * mult + adj
      end

      private def self.water_depth_allowed?(
        world : WorldView,
        cur : BlockPos,
        nxt : BlockPos,
        options : PathOptions,
      ) : Bool
        max_d = options.max_water_depth
        return true if max_d.nil?

        nxt_depth = Hazards.water_depth(world, nxt, max_d + 1)
        return true if nxt_depth <= max_d

        cur_depth = Hazards.water_depth(world, cur, max_d + 1)
        cur_depth > max_d && (nxt.y > cur.y || nxt_depth < cur_depth)
      end

      private def self.each_neighbor(
        world : WorldView,
        cur : BlockPos,
        origin : BlockPos,
        options : PathOptions,
        placed_under : Bool = false,
        &block : Step -> Nil
      ) : Nil
        in_water = world.water?(cur)
        standing_solid = placed_under || safe_stand_on?(world, cur.plus(0, -1, 0))
        cur_headroom = safe_headroom?(world, cur.plus(0, 2, 0))

        # 1. Cardinal moves: Walk, Swim, StepUp, Drop, Bridge, DigThrough
        CARDINAL.each do |dx, dz|
          nxt = cur.plus(dx, 0, dz)
          next unless within_radius?(nxt, origin, options.max_radius)

          if clearance_ok?(world, nxt)
            floor = nxt.plus(0, -1, 0)

            if safe_stand_on?(world, floor)
              if water_depth_allowed?(world, cur, nxt, options)
                move_kind = in_water && world.water?(nxt) ? MoveKind::Swim : MoveKind::Walk
                base_cost = move_kind == MoveKind::Swim ? 2.0 : 1.0
                yield Step.new(nxt, move_kind, cost: move_cost(world, nxt, base_cost, options))
              end
            elsif world.water?(nxt)
              if water_depth_allowed?(world, cur, nxt, options)
                yield Step.new(nxt, MoveKind::Swim, cost: move_cost(world, nxt, 2.0, options))
              end
            else
              # Check Drop into column (nxt.x, < nxt.y, nxt.z)
              emit_drop(world, cur, dx, dz, origin, options, &block)

              # Check Bridge across air gap
              if options.allow_bridge && standing_solid && !Hazards.void?(world, floor.y)
                floor_name = world.block_name(floor)
                if floor_name && world.passable?(floor) && !Hazards.hazard?(floor_name) && (placed_under || has_solid_neighbor?(world, floor)) && water_depth_allowed?(world, cur, nxt, options)
                  yield Step.new(nxt, MoveKind::Bridge, place_pos: floor, cost: move_cost(world, nxt, 4.0, options))
                end
              end
            end
          elsif options.allow_dig && standing_solid
            # DigThrough horizontally if landing floor is safe and solid
            floor = nxt.plus(0, -1, 0)
            if safe_stand_on?(world, floor) && water_depth_allowed?(world, cur, nxt, options)
              emit_dig_move(world, nxt, [nxt, nxt.plus(0, 1, 0)], options, &block)
            end
          end

          # StepUp / Jump (+1 Y)
          up_pos = cur.plus(dx, 1, dz)
          if within_radius?(up_pos, origin, options.max_radius)
            up_floor = up_pos.plus(0, -1, 0) # (x+dx, y, z+dz)
            if cur_headroom && clearance_ok?(world, up_pos) && safe_stand_on?(world, up_floor)
              if water_depth_allowed?(world, cur, up_pos, options)
                move_kind = in_water ? MoveKind::Swim : MoveKind::StepUp
                cost = in_water ? 2.2 : 1.6
                yield Step.new(up_pos, move_kind, cost: move_cost(world, up_pos, cost, options))
              end
            elsif options.allow_dig && standing_solid && safe_stand_on?(world, up_floor) && water_depth_allowed?(world, cur, up_pos, options)
              emit_dig_move(world, up_pos, [cur.plus(0, 2, 0), up_pos, up_pos.plus(0, 1, 0)], options, extra_cost: 0.8, &block)
            end
          end

          # Dig staircase down (-1 Y) when digging is allowed
          if options.allow_dig && standing_solid
            down_pos = cur.plus(dx, -1, dz)
            if within_radius?(down_pos, origin, options.max_radius) && !Hazards.void?(world, down_pos.y)
              down_floor = down_pos.plus(0, -1, 0)
              if safe_stand_on?(world, down_floor) && water_depth_allowed?(world, cur, down_pos, options)
                # Must clear (x+dx, y+1, z+dz), (x+dx, y, z+dz), and (x+dx, y-1, z+dz)
                cells = [cur.plus(dx, 1, dz), cur.plus(dx, 0, dz), down_pos]
                if cells.any? { |c| !world.passable?(c) }
                  emit_dig_move(world, down_pos, cells, options, extra_cost: 0.6, &block)
                end
              end
            end
          end
        end

        # 2. Safe Diagonals (no corner clipping and no hazardous corners)
        DIAGONAL.each do |dx, dz|
          nxt = cur.plus(dx, 0, dz)
          next unless within_radius?(nxt, origin, options.max_radius)
          next unless clearance_ok?(world, nxt)
          next unless safe_stand_on?(world, nxt.plus(0, -1, 0))
          next unless water_depth_allowed?(world, cur, nxt, options)

          c1 = cur.plus(dx, 0, 0)
          c2 = cur.plus(0, 0, dz)
          next unless clearance_ok?(world, c1) && clearance_ok?(world, c2)

          # Ensure corner floors aren't hazardous (e.g. lava/fire/cactus pits right at corners)
          c1_floor = world.block_name(c1.plus(0, -1, 0))
          c2_floor = world.block_name(c2.plus(0, -1, 0))
          next if Hazards.hazard?(c1_floor) || Hazards.hazard?(c2_floor)

          yield Step.new(nxt, MoveKind::Walk, cost: move_cost(world, nxt, 1.41421356, options))
        end

        # 3. Swim vertically up/down when in water
        if in_water
          swim_up = cur.plus(0, 1, 0)
          if within_radius?(swim_up, origin, options.max_radius) && clearance_ok?(world, swim_up) && water_depth_allowed?(world, cur, swim_up, options)
            yield Step.new(swim_up, MoveKind::Swim, cost: move_cost(world, swim_up, 2.0, options))
          end

          swim_down = cur.plus(0, -1, 0)
          if within_radius?(swim_down, origin, options.max_radius) && world.water?(swim_down) && clearance_ok?(world, swim_down) && water_depth_allowed?(world, cur, swim_down, options)
            yield Step.new(swim_down, MoveKind::Swim, cost: move_cost(world, swim_down, 2.0, options))
          end
        end

        # 4. Pillar straight up (+1 Y) when allowed and standing on solid ground
        if options.allow_pillar && standing_solid && !in_water && cur_headroom
          pillar_up = cur.plus(0, 1, 0)
          if within_radius?(pillar_up, origin, options.max_radius) && clearance_ok?(world, pillar_up)
            yield Step.new(pillar_up, MoveKind::Pillar, place_pos: cur, cost: move_cost(world, pillar_up, 5.0, options))
          end
        end
      end

      private def self.emit_drop(
        world : WorldView,
        cur : BlockPos,
        dx : Int32,
        dz : Int32,
        origin : BlockPos,
        options : PathOptions,
        &block : Step -> Nil
      ) : Nil
        nx = cur.x + dx
        nz = cur.z + dz

        (1..MAX_WATER_DROP).each do |depth|
          below_y = cur.y - depth
          break if Hazards.void?(world, below_y)

          blk = world.block_name(nx, below_y, nz)
          break unless blk
          break if Hazards.hazard?(blk)

          if world.water?(nx, below_y, nz)
            landing = BlockPos.new(nx, below_y, nz)
            if within_radius?(landing, origin, options.max_radius) &&
               Hazards.safe_fall?(depth, landing_is_water: true) &&
               clearance_ok?(world, landing) &&
               water_depth_allowed?(world, cur, landing, options)
              yield Step.new(landing, MoveKind::Drop, cost: move_cost(world, landing, 1.2 + depth * 0.4, options))
            end
            break
          elsif world.solid?(nx, below_y, nz)
            land_y = below_y + 1
            fall_blocks = cur.y - land_y
            break if fall_blocks <= 0

            landing = BlockPos.new(nx, land_y, nz)
            if within_radius?(landing, origin, options.max_radius) &&
               Hazards.safe_fall?(fall_blocks, landing_is_water: false) &&
               clearance_ok?(world, landing) &&
               water_depth_allowed?(world, cur, landing, options)
              yield Step.new(landing, MoveKind::Drop, cost: move_cost(world, landing, 1.1 + fall_blocks * 0.5, options))
            end
            break
          end
        end
      end

      private def self.emit_dig_move(
        world : WorldView,
        target : BlockPos,
        cells : Array(BlockPos),
        options : PathOptions,
        extra_cost : Float64 = 0.0,
        &block : Step -> Nil
      ) : Nil
        return if Hazards.void?(world, target.y)

        digs = [] of BlockPos
        dig_total_cost = 0.0

        cells.each do |c|
          blk = world.block_name(c)
          return unless blk
          return if Hazards.hazard?(blk)
          next if world.passable?(c)

          return unless Hazards.safe_to_dig?(world, c)
          digs << c
          dig_total_cost += Hazards.dig_cost(blk)
        end

        return if digs.empty?

        yield Step.new(
          pos: target,
          move: MoveKind::DigThrough,
          dig_positions: digs,
          cost: move_cost(world, target, 1.5 + extra_cost + dig_total_cost, options),
        )
      end

      private def self.reconstruct_path(
        came_from : Hash(BlockPos, {BlockPos, Step}),
        start : BlockPos,
        current : BlockPos,
      ) : Array(Step)
        steps = [] of Step
        node = current
        while node != start
          prev, step = came_from[node]
          steps << step
          node = prev
        end
        steps.reverse!
        steps
      end
    end
  end
end
