# Rosegold Capability and Gap Matrix

This document audits `RosegoldMC/rosegold.cr` at pinned commit `d06b12e585115c5af9732592744d280011b814d6` (`v0.13.0`, supporting Minecraft up to `26.4.1` including `26.1`). `rosegold-dragon` compiles a single-version client by placing `require "rosegold/26.1"` before any other `require "rosegold"`.

All gaps listed below will be implemented directly in `rosegold-dragon` on top of `rosegold.cr` and local LLMs, with no Baritone, no Fabric automation mods, and no external botting clients.

## Existing `rosegold.cr` Capabilities (`d06b12e`)

| Area | Available APIs in `rosegold.cr` | Notes |
| --- | --- | --- |
| Connection and Auth | `Rosegold::Client.new(host, port, offline: ...)`, `Rosegold::Bot.new`, `Bot#join_game`, `Bot#disconnect`, `Bot.run`, `ReconnectPolicy` | Supports offline-mode local eval servers as well as authenticated servers and automatic reconnect loops. |
| Protocol Pinning | `require "rosegold/26.1"` (`COMPILE_ONLY_VERSION = "26.1"`) | Compiles only protocol `775` (`26.1`), shrinking build time and binary size. |
| Player Vitals and State | `bot.location`, `bot.eyes`, `bot.health`, `bot.food`, `bot.saturation`, `bot.gamemode`, `bot.effects`, `bot.experience_level`, `bot.dead?`, `bot.respawn` | Live server-synchronized player attributes, status effects, and auto-respawn hook on `Event::Died`. |
| World and Entity Reads | `bot.world` (`Dimension`), `bot.world.name`, `bot.world.time_of_day`, `bot.block_at`, `bot.find_block`, `bot.find_blocks`, `bot.entities`, `bot.entity`, `bot.nearest_entity`, `bot.riding` | Detached `BlockSnapshot` and `EntitySnapshot` records over loaded chunks and tracked entities. |
| Physics and Movement | `bot.move_to`, `bot.stop_moving`, `bot.look_at`, `bot.look=`, `bot.keys`, `bot.sprint`, `bot.sneak`, `bot.start_jump`, `bot.jump_by_height`, `bot.land_on_ground`, `Physics::MovementStuck` | Accurate vanilla physics and water buoyancy, but `move_to` walks in a straight line and raises `MovementStuck` when blocked. |
| Mining and Interaction | `bot.start_digging`, `bot.stop_digging`, `bot.dig`, `bot.attack`, `bot.estimated_break_ticks`, `bot.block_break_progress`, `bot.place_block_against`, `bot.use_hand`, `bot.start_using_hand`, `bot.stop_using_hand`, `bot.eat`, `bot.eat!` | Client-side break-time estimation accounts for tool, enchantments, haste, and water, but `dig` is open-loop and does not verify server block removal. |
| Inventory and Containers | `bot.inventory.count`, `bot.inventory.pick`, `bot.inventory.player_inventory_slots`, `bot.inventory.withdraw_at_least`, `bot.inventory.deposit_at_least`, `bot.hotbar_selection=`, `bot.swap_hands`, `bot.open_container`, `bot.open_container_handle`, `FurnaceMenu`, `ChestMenu` | Full window synchronization, durability-aware tool selection, and typed container menus including `FurnaceMenu` (`ingredient`, `fuel`, `result`). |
| Crafting and Enchanting | `bot.recipes_for`, `bot.can_craft?`, `bot.craft`, `bot.craft_all`, `bot.craft_pattern`, `bot.enchant` | Supports both synchronized recipe-book crafting and manual 2x2 or 3x3 pattern placement with an optional table position. |
| Events and Boss Bars | `Event::Tick`, `Event::HealthChanged`, `Event::Died`, `Event::ExperienceChanged`, `Event::ContainerOpened`, `Event::ContainerClosed`, `Clientbound::BossEvent` tracking | Synchronous event emitter on `Bot` and `Client`, plus upstream boss bar state tracking for the Ender Dragon health bar. |
| Spectating and Takeover | `Rosegold::SpectateServer`, `ManualControl`, `Intervention` | Optional local Minecraft spectator server (`--spectate-port`) for live visual debugging of runs. |

## Gaps to Build in `rosegold-dragon`

| Capability Gap | Why It Is Needed | Target Milestone | Planned Implementation |
| --- | --- | --- | --- |
| 3D A* Pathfinding | `bot.move_to` only walks straight lines and fails on walls, cliffs, rivers, trees, and caves. | M1 | Implement grid-based 3D A* over `bot.world` chunks supporting step-up jumps, safe drops, diagonal clearance, swimming, and optional 1x2 tunneling or pillaring. |
| Hazard Avoidance | Raw physics will walk into lava, fire, cacti, magma blocks, deep ravines, or active creepers. | M1 | Add terrain cost penalties in A* plus a tick-level safety reflex layer that cancels movement on lethal hazards and triggers emergency eating or retreat. |
| Smelting Loop | `FurnaceMenu` exposes raw slot handles, but there is no high-level smelting workflow. | M1 | Build a `smelt` skill that places or opens a furnace, loads raw ore and coal/planks, monitors `FurnaceMenu#result` across ticks, and collects output ingots safely. |
| Confirmed Mining and Drop Pickup | `bot.dig(ticks)` does not confirm block removal or walk over dropped item entities. | M0 (baseline), M1 (hardened) | M0 adds a confirmed `start_digging` loop checking `bot.block_at`, leaf clearance, and `"item"` entity pickup. M1 adds tool auto-selection, vein mining, and anti-lava peek checks. |
| Combat Cooldown, Shield, and Bow | `bot.attack` swings immediately without attack-speed pacing, shield timing, or projectile ballistics. | M1 (melee/shield), M2-M4 (bow) | Track vanilla weapon cooldown ticks, strafe and kite melee mobs, hold offhand shield (`start_using_hand(:off_hand)`) against skeletons and creepers, and compute gravity-compensated bow pitch. |
| Armor and Hotbar Management | `inventory.pick` selects tools on demand, but armor slots are not auto-equipped and hotbar slots can fill with junk. | M1 | Add a loadout manager that equips the strongest armor pieces into `PlayerMenu` armor slots and maintains reserved hotbar slots for sword, pickaxe, axe, blocks, food, and water bucket. |
| Shelter and Portal Building | `place_block_against` sends a single placement packet without verifying block state or multi-block blueprints. | M1 (shelter), M2 (Nether portal) | Build confirmed block placement with sneak-bridging, simple night-shelter blueprints, and both mined-obsidian and lava-water bucket-cast Nether portal builders. |
| Stronghold Triangulation | Finding the stronghold requires throwing Eyes of Ender and solving geometry from their flight paths. | M3 | Track spawned `eye_of_ender` entity positions over 20 to 40 ticks across two spaced throws, intersect horizontal rays, navigate to the intersection, and dig down safely. |
| Ender Dragon Fight | The final encounter combines vertical crystal targeting, knockback survival, dragon breath avoidance, and perch melee windows. | M4 | Use tracked entities and `BossEvent` health state to destroy exposed and caged End crystals with bow or pillar-and-shield, deploy water bucket on launch, avoid area-effect clouds, and attack during perch phases. |
| Compact Snapshot Encoding | Raw chunk sections and entity tables exceed local LLM context budgets and degrade reasoning latency. | M0 (baseline), M1-M4 (phase views) | M0 implements `StateSnapshot` with deterministic trimming to `<= 2,000` estimated tokens. Later milestones add progression-aware summaries (nearby ores, shelter status, Nether structures, crystal count, and boss health). |

## Re-audit, 2026-12-26

Checked against `RosegoldMC/rosegold.cr` main and `rosegold-dragon` main `8bfc75a`.

**Upstream drift: none.** rosegold.cr main is still `d06b12e585115c5af9732592744d280011b814d6` (0 commits since the audit above, latest tag `v0.13.0`). Nothing in the list was fixed upstream, and the pinned shard is current.

### Status of the gaps this repository planned to build

| Capability gap | Status on `8bfc75a` | Evidence | Blocks |
| --- | --- | --- | --- |
| 3D A* pathfinding | Done | `src/nav/astar.cr`, `src/nav/executor.cr`, `spec/nav/` | Nothing. Long-distance travel still needs segmenting (M3). |
| Hazard avoidance | Done for the overworld | `src/nav/hazards.cr`, `src/skills/safety.cr` | M2 needs a Nether profile and ghast and fireball reflexes. |
| Smelting loop | Done | `Skills::Smelt.run` in `src/skills/craft_smelt.cr` | Nothing. |
| Confirmed mining and drop pickup | Partly done | `mine_block_confirmed` and drop pickup in `src/skills/gather.cr`. No vein mining and no lava peek check. | M2 (iron mining underground). |
| Combat cooldown, shield, and bow | Partly done | `Combat.cooldown_ticks_for` paces melee. No shield, no bow, no strafing anywhere in `src/`. | M2 (shield against blazes), M4 (bow for crystals). |
| Armor and hotbar management | Not started | No armor or hotbar code in `src/`. | M3 and M4 entry kit. |
| Shelter and portal building | Shelter done, portal not started | `src/skills/build.cr` | M2. |
| Stronghold triangulation | Not started | | M3. |
| Ender Dragon fight | Not started | | M4. |
| Compact snapshot encoding | Baseline done, phase views not started | `StateSnapshot#bounded` in `src/brain/snapshot.cr`; `KEY_BLOCKS` is a fixed overworld list. | M2 to M4. |

### Corrections to the capability table above

- "Accurate vanilla physics and water buoyancy" is too strong. Water is an approximation (upstream #57), and lava, climbing, and explosion knockback are not modelled at all.
- Boss bar state lives on `Client` (`bot.client.boss_bar_states`), not on `Bot`, and has no Bot-level event (upstream #280).
- `EntitySnapshot` carries id, uuid, type, position, velocity, yaw, pitch, and `on_ground` only. Tracked entity data (for example the dragon's phase) must be read from `bot.world.entities[id].tracked_data`.

### Upstream capabilities that M2 to M4 depend on

| Need | Milestone | Upstream state at `d06b12e` | Upstream issue | Severity for this project |
| --- | --- | --- | --- | --- |
| Dimension change through a portal | M2, M3, M4 | Handled: `Respawn` swaps the dimension, and `bot.world.name` reads it. No event; the bot polls. | #303 (open) | Workable. Poll `bot.world.name`. |
| Lava movement | M2 | Not modelled. A bot in lava runs air physics and is corrected by the server. | #57 (open, lava is a listed item) | High, mitigated by avoidance only. A lava fall is treated as fatal. |
| Explosion knockback | M2 (ghast), M4 (crystals) | No explosion packet handler. | #270 (open) | Medium. Expect a server position correction after a blast. |
| Climbing (ladders, vines) | M3 | Not modelled. | #265 (open) | Low. The bot digs staircases and does not use ladders. |
| Bed use confirmation | M3, M4 | `use_hand` on a bed works; no sleep state or spawn-set confirmation. | #300 (open) | Low. Confirm by the chat message or by dying once in a test. |
| Boss bar on `Bot` | M4 | State on `Client` only. | #280 (open) | Low. Read it from `bot.client`. |
| Boat steering | M3 (ocean crossings) | Not implemented. | #274, #304 (open) | Medium, seed dependent. The bot swims. |
| Fall damage estimate | M2 to M4 | Fall distance tracked; no estimate API. | #273 (open) | Low. `Nav::Hazards.safe_fall?` covers it locally. |
| Ender dragon part entities | M4 | The dragon is one pickable 16 x 8 box. Vanilla targets 8 part entities and quarters damage on every part except the head, so every Rosegold melee hit counts as a body hit. | #430 (filed 2026-12-26) | Critical for the M4 perch phase. Workaround: send `Serverbound::Attack` with id `dragon_id + 1` (the head) through `bot.client`. |
| Leaving the End after the kill | M4 | The win game event is only logged, and `Bot#respawn` does nothing while health is above zero. | #431 (filed 2026-12-26) | Critical for ending a run cleanly, not for scoring the kill. Workaround: queue `Serverbound::ClientStatus.new(:respawn)` through `bot.client`. |

Nothing upstream blocks M2 outright. The two critical gaps are both in M4 and both have a local workaround, so they do not block starting M4 either. They were filed because a workaround that pokes at `bot.client` is fragile.

Issues filed in this audit:

- https://github.com/RosegoldMC/rosegold.cr/issues/430
- https://github.com/RosegoldMC/rosegold.cr/issues/431

No new issue was filed for lava, explosions, climbing, portals, beds, boss bars, boats, or fall damage, because each already has an open upstream issue.
