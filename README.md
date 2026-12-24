# Shear-Force

Shear-Force is a standalone Roblox arena game prototype about clumsy robot fighters, physical objects, and opportunistic combat.

## Current milestone

Pass 2 adds two physical objects to the Pass 1 movement baseline: a sword and a rock the robot can pick up, carry, and throw (set the power with the right mouse button, throw with the left, along a previewed arc through the crosshair). Pass 1 built one controllable robot in a graybox arena with a low crate, to learn whether momentum, procedural foot placement, and recoverable trips feel deliberate. Swinging, hits, and limb damage come later.

Pass 4 (in progress) adds a two-player duel in the same arena: two server-assigned fighters, server-owned movement with client prediction. `Tuning.Duel.Mode` selects `"Duel"` (default) or `"Practice"` (the Pass 3 solo build with the practice robot, F3 damage keys and R reset). For the duel, start a local server with two clients in Studio (Test > Clients and Servers). In the duel, R does nothing, and items, swings and damage are not wired yet.

- [Project handoff](HANDOFF.md)
- [Pass 4 implementation prompt](docs/milestones/PASS-04/PROMPT.md)
- [Pass 3 implementation prompt](docs/milestones/PASS-03/PROMPT.md)
- [Pass 2 implementation prompt](docs/milestones/PASS-02/PROMPT.md)
- [Pass 1 implementation prompt](docs/milestones/PASS-01/PROMPT.md)

The place must contain the authored assets `Workspace.ShearForceSword` (a Model) and `Workspace.ShearForceRock` (a MeshPart). Without one, its item is left out and a warning names the missing asset; no placeholder is generated.

## Setup

From this checkout (PowerShell or Git Bash):

```powershell
rokit install                     # rojo 7.7.1, StyLua 2.6.0, selene 0.32.0, luau-lsp 1.70.1, luau 0.748.0
python tools/check.py             # every offline check (build, wiring, format, lint, types, tests, whitespace)
rojo serve default.project.json --port 34872
```

Connect only the separate Shear-Force place to this project through the Rojo plugin, then play solo. If another project owns port 34872, coordinate the switch with its owner; do not use a different port.

Edit on disk. Claude must not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest. For a required Studio-only change, Claude supplies one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps. Passes 1 and 2 need no Studio-only change (the item assets are already saved in the place).

## Controls

| Input | Action |
|---|---|
| W A S D | Move, relative to the camera |
| Mouse | Aim: the robot turns to face the centre crosshair (even idle); the camera sits over the robot's right shoulder (cursor locked to centre) |
| Left Shift (hold) | Sprint |
| Space | Get up when down (after 0.8 s, once there is clear floor) |
| E | Pick up the highlighted item (one at a time, in the right hand; the left once the right arm is lost) |
| Right mouse (hold, release) | Charge the throw power (meter under the crosshair, MAX at the cap) and set it where you release; the meter and the dotted arc stay. A quick click sets the quick toss. Right click again cancels the set power |
| Left mouse | With a power set (or charging): throw the held item once. The arc passes through the crosshair: it lands on the crosshair's point when that is in reach, otherwise it crosses the crosshair and falls short. With the sword and no power set (Pass 3): tap for a quick cut, hold and release for a slower committed cut, aimed at the crosshair's direction and height. A swing blocks throwing until it recovers. With the rock or an empty hand and no power set, nothing happens |
| Q | Toggle first person (on the feet only; the view returns to the shoulder while down) |
| R | Reset the robot (every injury repaired), both items and the practice robot (every region repaired) to their spawns, from any state |
| F3 | Toggle the debug display (item states, last impact, charge, damage, injuries) |
| 1-6, Z, X, C (F3 shown only) | Debug: 1-6 pick one of the player's components (head, torso, left arm, right arm, left leg, right leg); Z hits it with a glance, X a clean quick cut, C a clean committed cut |
| M | Free or re-lock the cursor (freeing it cancels a charge) |

A practice robot stands just past the crate's far face (Pass 3). A cut stops at the first thing the blade meets: a target region (head, torso, either arm or either leg) or the arena (crate, wall, floor). A label at the contact names it and says "clean" or "glance", and F3 shows the details. The robot is not solid: you can walk through it.

Each region takes damage until it breaks (Phase 3): head 2, torso 3, each arm 3, each leg 4. A glance deals 1, a clean quick cut 2, a clean committed cut 3, and only the first region the blade meets is damaged. Damaged parts scorch, a broken region falls off as debris and no longer takes hits, and a board over the target lists all six. Losing the head or torso puts the target down (later hits deal nothing); losing an arm or leg does not. R repairs it.

The player robot has the same six components and rules (Phase 4; damage them with the F3 debug keys):
- **Holding arm lost:** the held item drops once and any throw or swing is cancelled.
- **One arm:** the other hand picks up, tosses and throws, and makes quick cuts only.
- **No arms:** the robot can still move and aim.
- **One leg:** the robot hops, at 6 studs/s, with no sprint, quick cuts and full throws.
- **No legs:** it crawls at 3 studs/s, makes light throws only (35% power) and cannot swing.
- **Head or torso lost:** the robot goes down for good; press R.

A fall drops the held item and cancels a pending throw or swing; losing window focus, freeing the cursor or R also cancels them. A left click after any cancel throws nothing. An item that leaves the arena returns to its spawn.

Bindings live in `Tuning.Bindings` in [src/shared/Tuning.luau](src/shared/Tuning.luau).

## Items

| Item | Spawn (planar) | Quick toss (quick right click) | Full charge |
|---|---|---|---|
| Sword | (-3.8, -3.5), beyond the crate's -X end, lying flat | 30 studs/s | 62 studs/s after 1.0 s |
| Rock | (3.6, -1.8), beyond the crate's +X end | 36 studs/s | 80 studs/s after 0.8 s |

Tuning paths: `Tuning.Swing` (hold threshold, windup, active window, recovery and arc per cut, aim height limits), `Tuning.Strike` (blade sampling, clean and glance thresholds, cue time), `Tuning.Practice` (target spot), `Tuning.Pickups` (reach, aim cone, per-item spawn, grip, collision and throw feel in `Items`), `Tuning.Pickups.Throw` (gravity, tap time, nearest out-of-reach aim point, inherited velocity, settling, drop spin), `Tuning.Pickups.Preview` (arc length and dots), `Tuning.Camera` (shoulder offset, distance, `FirstPerson`).

## Layout

| Path | In Studio | Role |
|---|---|---|
| `src/shared` | `ReplicatedStorage.ShearForce` | Tuning and the pure simulation: movement (World, Locomotion, Footing, Controller, FixedStep) and items (Pickups owns item state; ItemFlight owns launch, flight, settling and the preview), plus PickupAssets (finding and posing the authored assets) |
| `src/server` | `ServerScriptService.ShearForce` | `Arena` builds the graybox arena from `Tuning.Arena` and parks the item assets, anchored, at their spawns |
| `src/client` | `StarterPlayer.StarterPlayerScripts.ShearForceClient` | `Main` plus input, camera (shoulder and first person), robot presentation (including the fall ragdoll), pickup view (highlight, hint, item poses), throw view (crosshair, held label, charge meter, trajectory preview) and debug display |
| `tests` | not synced | Offline specs run by `tools/run_tests.py` with the Luau CLI |
| `tools` | not synced | `check.py`, `run_tests.py`, `update_luau_types.py`, Roblox type definitions |

All tuning (speeds, grip, reach, step timing, wobble and fall thresholds, recovery timing, rig and arena dimensions) is in [src/shared/Tuning.luau](src/shared/Tuning.luau).
