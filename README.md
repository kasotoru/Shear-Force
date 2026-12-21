# Shear-Force

Shear-Force is a standalone Roblox arena game prototype about clumsy robot fighters, physical objects, and opportunistic combat.

## Current milestone

Pass 1 builds one controllable robot in a graybox arena with a low crate. The goal is to learn whether momentum, procedural foot placement, and recoverable trips feel deliberate before adding weapons.

- [Project handoff](HANDOFF.md)
- [Pass 1 implementation prompt for Claude](docs/milestones/PASS-01/PROMPT.md)

## Local workflow

Run Rojo from this checkout once Pass 1 adds `default.project.json`.

```powershell
rojo serve default.project.json --port 34872
```

Connect only the separate Shear-Force place to this project. If another project owns port 34872, coordinate the switch with its owner.

Edit on disk. Claude must not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest. For a required Studio-only change, Claude supplies one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

This checkout contains the Pass 1 brief and handoff. The Rojo project, controls, and movement prototype are pending implementation.
