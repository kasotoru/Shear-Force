# Shear-Force

Shear-Force is a standalone Roblox arena game prototype about clumsy robot fighters, physical objects, and opportunistic combat.

## Current milestone

Pass 2 adds two physical objects to the Pass 1 movement baseline: a sword and a rock the robot can pick up, carry, and throw (set the power with the right mouse button, throw with the left, along a previewed arc through the crosshair). Pass 1 built one controllable robot in a graybox arena with a low crate, to learn whether momentum, procedural foot placement, and recoverable trips feel deliberate. Swinging, hits, and limb damage come later.

- [Project handoff](HANDOFF.md)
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
| E | Pick up the highlighted item (one at a time, in the right hand) |
| Right mouse (hold, release) | Charge the throw power (meter under the crosshair, MAX at the cap) and set it where you release; the meter and the dotted arc stay. A quick click sets the quick toss. Right click again cancels the set power |
| Left mouse | Throw the held item once at the set power. The arc passes through the crosshair: it lands on the crosshair's point when that is in reach, otherwise it crosses the crosshair and falls short. Nothing happens with no power set |
| Q | Toggle first person (on the feet only; the view returns to the shoulder while down) |
| R | Reset the robot and both items to their spawns, from any state |
| F3 | Toggle the debug display (item states, last impact, charge) |
| M | Free or re-lock the cursor (freeing it cancels a charge) |

A fall drops the held item and cancels a pending throw; losing window focus or freeing the cursor also cancels it. A left click after any cancel throws nothing. An item that leaves the arena returns to its spawn.

Bindings live in `Tuning.Bindings` in [src/shared/Tuning.luau](src/shared/Tuning.luau).

## Items

| Item | Spawn (planar) | Quick toss (quick right click) | Full charge |
|---|---|---|---|
| Sword | (-3.8, -3.5), beyond the crate's -X end, lying flat | 30 studs/s | 62 studs/s after 1.0 s |
| Rock | (3.6, -1.8), beyond the crate's +X end | 36 studs/s | 80 studs/s after 0.8 s |

Tuning paths: `Tuning.Pickups` (reach, aim cone, per-item spawn, grip, collision and throw feel in `Items`), `Tuning.Pickups.Throw` (gravity, tap time, nearest out-of-reach aim point, inherited velocity, settling, drop spin), `Tuning.Pickups.Preview` (arc length and dots), `Tuning.Camera` (shoulder offset, distance, `FirstPerson`).

## Layout

| Path | In Studio | Role |
|---|---|---|
| `src/shared` | `ReplicatedStorage.ShearForce` | Tuning and the pure simulation: movement (World, Locomotion, Footing, Controller, FixedStep) and items (Pickups owns item state; ItemFlight owns launch, flight, settling and the preview), plus PickupAssets (finding and posing the authored assets) |
| `src/server` | `ServerScriptService.ShearForce` | `Arena` builds the graybox arena from `Tuning.Arena` and parks the item assets, anchored, at their spawns |
| `src/client` | `StarterPlayer.StarterPlayerScripts.ShearForceClient` | `Main` plus input, camera (shoulder and first person), robot presentation (including the fall ragdoll), pickup view (highlight, hint, item poses), throw view (crosshair, held label, charge meter, trajectory preview) and debug display |
| `tests` | not synced | Offline specs run by `tools/run_tests.py` with the Luau CLI |
| `tools` | not synced | `check.py`, `run_tests.py`, `update_luau_types.py`, Roblox type definitions |

All tuning (speeds, grip, reach, step timing, wobble and fall thresholds, recovery timing, rig and arena dimensions) is in [src/shared/Tuning.luau](src/shared/Tuning.luau).
