# Shear-Force — Claude handoff

Read this file and the [active milestone prompt](docs/milestones/PASS-01/PROMPT.md) at session start. Inspect the current checkout before editing.

## 1. Repository and workflow

- Origin is `https://github.com/kasotoru/Shear-Force.git`. The inspected baseline was `main` at `f76df4a` with a title-only README. Verify the current branch, HEAD, status, and tracked files.
- This is a separate Roblox project. Keep its sources and place in the Shear-Force workflow.
- Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.
- The intended Rojo layout is `src/shared` for tuning and testable movement logic, `src/server` for arena and robot lifecycle, and `src/client` for input, camera, and local feedback. Follow the active prompt and current sources.

## 2. Current task

**Pass 1 is authorized and implementation is pending.** Build a single-player graybox with a controllable robot, momentum-based movement, procedural foot contacts, a low crate, and readable stumble, fall, and recovery behavior. Use intact legs for this pass. Hits, injuries, pickups, and throwing belong to later passes.

Planned keyboard controls are WASD for movement, mouse for camera, Left Shift for sprint, and Space for recovery when down. The prompt defines the acceptance checks.

## 3. Evidence and continuity

- **STATIC.** This brief and repo baseline were inspected. No gameplay or Rojo build evidence exists for Pass 1 yet.
- **SCRIPT-RUNTIME.** Claude records targeted offline checks and results here as they become available.
- **FOUNDER VERIFICATION.** Live movement feel, foot contact, crate collisions, and recovery timing await the Founder's verification.

At handoff, record baseline, changed paths, actual bindings, tuning locations, validation commands and results, limitations, and the next Founder checks. Stop at Pass 1.
