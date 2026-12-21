# Claude implementation prompt — Shear-Force Pass 1 — Movement, footing, and trips

You are Claude Code, the implementation engineer for **Shear-Force**, a standalone Roblox arena game. ChatGPT provides the technical brief and independent review. The Founder owns product decisions, Studio interaction, playtest acceptance, and merge decisions.

**Implement Pass 1 only.** Deliver an inspectable on-disk project and offline evidence. Stop at the Pass 1 boundary.

## 1. Objective

Build a repeatable, single-player graybox where the Founder can run the same route at two speeds, catch a bad step, or trip over a low crate.

> Camera-relative input → planar velocity and momentum → procedural foot contacts → stable step, recoverable stumble, or fall → regain control and retry.

A jog around the crate should feel responsive. A sprint with a late cut or reversal should need a recovery step. Ease off or steer with the fall early enough and the robot can stay upright. A risky maneuver should produce a readable consequence that the player can learn to repeat or avoid.

## 2. Baseline and repository safety

- Work in a dedicated checkout of `https://github.com/kasotoru/Shear-Force.git`. The inspected baseline was `main` at `f76df4a` with only a title README. Verify remote, branch, HEAD, status, tracked files, and any local changes before editing.
- Read `README.md`, `HANDOFF.md`, and this prompt. Keep the prompt at `docs/milestones/PASS-01/PROMPT.md`. Copy the supplied docs into this checkout if they were delivered with the task and are missing.
- Start `claude/pass-01-movement` from `origin/codex/pass-01-handoff` while the bootstrap docs are on that branch. If the docs have since landed on `main`, start from the current `origin/main` instead. Preserve existing local edits. Keep the review focused on Pass 1. Report the local branch and delivery state. Push or open a draft PR only if the Founder has authorized remote delivery. Do not merge.
- Keep this project independent of TFM and Chassis Theory. The milestone format is the reference.

## 3. Binding Studio and Rojo workflow

**Edit on disk and keep Rojo on 34872. Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.**

- Prefer a source-built arena and rig that can be delivered through Rojo with no Studio-only authoring. Bootstrap a minimal `default.project.json` if needed. Map only Shear-Force sources into the prototype place.
- Use `rojo serve default.project.json --port 34872` when serving. Check the existing listener before claiming the port. If another project owns it, preserve that process, finish offline work, and report the conflict. Do not use a substitute port.
- If a Studio-only change is needed, provide **one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps**. The snippet must be safe to rerun and scoped to the separate Shear-Force place. Leave execution to the Founder.
- Build artifacts belong in a temporary or ignored location. Do not save or publish a Studio place.

## 4. Prototype scope

1. **One small arena.** Flat floor, clear spawn and running lane, room to turn past the crate, and one low stationary crate. Give the crate a top the robot can step onto with a good plant and an edge that can intercept a late swing foot. Record rig and crate dimensions as editable starting values.
2. **One graybox robot.** Head, torso, left and right arms, and left and right legs should be visually identifiable. Use lightweight primitives and a simple collision body. Keep presentation limbs separate from the upright body collision so the gait does not fight the movement controller.
3. **Vector locomotion.** WASD supplies a normalized camera-relative desired vector. Mouse controls the camera. Left Shift requests sprint. Track actual planar velocity separately and move it toward intent using time-based acceleration and braking. Keep facing and travel separately representable. Use one movement owner, a stable camera, and tunable walk and sprint limits.
4. **Procedural foot placement.** Represent each foot as planted, stepping, or recovering. Use ground and obstacle queries to choose a reachable contact from projected body motion. Keep planted feet anchored through the stance and move stepping feet to their targets on a short arc. Handle missing ground, the crate face and top, and invalid or unreachable targets. Foot placement must feed the balance decision.
5. **Stumble and recovery.** Use planted support, projected body motion, and reachable next contact to decide when balance is at risk. An obstructed swing foot can cause a trip if the robot is moving quickly enough and lacks a reachable recovery step. Show the start of a stumble through torso pitch and a visible recovery step. Let braking or steering into the step save a recoverable stumble. Fall if the robot cannot regain support in the recovery window.
6. **Controlled fall and retry.** Give the fall a brief physical tumble or constrained knockdown and hand off cleanly between movement and fall control. Space requests recovery when down. Check for clear floor and body clearance before standing. Supply a repeatable reset to the original spawn and document its binding. Reset clears velocity, balance, contacts, and temporary state. Guard against duplicate controllers or leftover connections after reset or respawn.
7. **Optional debug display.** Include a toggle for actual velocity, planted contacts, intended next plant, current movement state, and the last stumble or fall reason. Keep the default view clear. Put speeds, reach, step timing, wobble thresholds, and recovery timing in one obvious tuning module.

Keyboard and mouse are sufficient for this slice. Defer weapons, pickups, throws, combat hits, limb health or severing, enemies, multiplayer match flow, progression, and additional arenas.

## 5. Acceptance checks

| Scenario | Expected result |
|---|---|
| Walk the open lane, release input, and change direction at a jog | Movement settles predictably. Feet alternate and hold contact during stance. Routine corrections stay upright. |
| Sprint straight, then try the same sharp turn | Straight sprint can remain stable. A turn beyond the available foothold produces a visible stumble. Repeated reversals can lead to a fall. |
| Repeat a recoverable turn and ease off or steer into the catch step | Recovering support keeps the robot upright. Continuing to overcommit can tip it over. |
| Approach the low crate slowly, then clip its edge at sprint speed | A reachable top contact can support a step. An obstructed late swing foot can produce a trip. A near pass without contact can stay upright. |
| Fall next to the crate, get up, and reset several times | Recovery or reset restores responsive controls and a clean stance. The robot does not stand inside the crate or retain stale step targets. |

Design for comparable behavior across frame rates. Use elapsed time consistently. Do not turn input changes into a random trip counter or an automatic fall on every crate overlap.

## 6. Offline validation and handoff

- Reuse the repo's tools when present. Run a Rojo build and inspect the sourcemap or built hierarchy for the intended script wiring. Run targeted Luau checks and `git diff --check`. If an offline runner is available, cover acceleration and braking, stable straight sprint, failed versus recovered steps, and clean state reset. Identify any missing tooling and the resulting evidence gap.
- Report exact commands and results, with **STATIC** and **SCRIPT-RUNTIME** evidence labeled accurately. Live foot contact, collision feel, camera behavior, and fall timing remain **pending Founder verification**.
- Update `README.md` and `HANDOFF.md` with real setup commands, bindings, tuning paths, changed files, validation results, assumptions, and limitations. Give the Founder the short acceptance checklist above with the actual test scene and reset control.
- Stop after Pass 1. Later passes can feed hit impulses and limb availability into the same movement behavior after the Founder has tested this slice.
