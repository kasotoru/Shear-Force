# Shear-Force

Shear-Force is a standalone Roblox arena game prototype about clumsy robot fighters, physical objects, and opportunistic combat.

## Current milestone

Pass 1 builds one controllable robot in a graybox arena with a low crate. The goal is to learn whether momentum, procedural foot placement, and recoverable trips feel deliberate before adding weapons.

- [Project handoff](HANDOFF.md)
- [Pass 1 implementation prompt for Claude](docs/milestones/PASS-01/PROMPT.md)

## Setup

From this checkout (PowerShell or Git Bash):

```powershell
rokit install                     # rojo 7.7.1, StyLua 2.6.0, selene 0.32.0, luau-lsp 1.70.1, luau 0.748.0
python tools/check.py             # every offline check (build, wiring, format, lint, types, tests, whitespace)
rojo serve default.project.json --port 34872
```

Connect only the separate Shear-Force place to this project through the Rojo plugin, then play solo. If another project owns port 34872, coordinate the switch with its owner; do not use a different port.

Edit on disk. Claude must not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest. For a required Studio-only change, Claude supplies one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps. Pass 1 needs no Studio-only change.

## Controls (Pass 1)

| Input | Action |
|---|---|
| W A S D | Move, relative to the camera |
| Mouse | Aim: the robot turns to face where you aim (even idle) and the camera stays hooked behind it (cursor locked to centre) |
| Left Shift (hold) | Sprint |
| Space | Get up when down (after 0.8 s, once there is clear floor) |
| R | Reset to the spawn pad |
| F3 | Toggle the debug display |
| M | Free or re-lock the cursor |

Bindings live in `Tuning.Bindings` in [src/shared/Tuning.luau](src/shared/Tuning.luau).

## Layout

| Path | In Studio | Role |
|---|---|---|
| `src/shared` | `ReplicatedStorage.ShearForce` | Tuning and the pure movement simulation (World, Locomotion, Footing, Controller, FixedStep) |
| `src/server` | `ServerScriptService.ShearForce` | `Arena` builds the graybox arena from `Tuning.Arena` |
| `src/client` | `StarterPlayer.StarterPlayerScripts.ShearForceClient` | `Main` plus input, camera, robot presentation (including the fall ragdoll) and debug display |
| `tests` | not synced | Offline specs run by `tools/run_tests.py` with the Luau CLI |
| `tools` | not synced | `check.py`, `run_tests.py`, `update_luau_types.py`, Roblox type definitions |

All tuning (speeds, grip, reach, step timing, wobble and fall thresholds, recovery timing, rig and arena dimensions) is in [src/shared/Tuning.luau](src/shared/Tuning.luau).
