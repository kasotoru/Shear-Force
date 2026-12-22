Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force — Responsive movement and readable trips

## Goal

Make the robot satisfying to steer around the arena. The player should be able to sprint a figure eight around the crate, stop beside it on purpose, and reverse smoothly. Keep the procedural feet and the clumsy robot character. Save full stumble and ragdoll reactions for readable events such as catching a foot on the crate, losing usable ground at an edge, or taking a hard collision.

## Start here

- Work in the standalone `kasotoru/Shear-Force` checkout. Inspect the current branch, status, staged changes, and `HANDOFF.md` before editing. The audit covered the working tree on `claude/pass-01-articulation-balance`, including staged changes. Preserve that work and base this follow-up on the intended current source.
- Read only the files needed for the active phase. Keep the existing arena, low crate, articulated head and waist, hands and grip points, camera controls, and keybinds. Leave pickups, throwing, and combat for later passes.
- Use the existing Rokit pins and Rojo mapping. If serving, use `rojo serve default.project.json --port 34872`. Check the listener first and report if another project owns the port. Leave Studio execution to the Founder.

## Phase gates and reporting

**Start with Phase 1 only. Stop after every phase and wait for explicit Founder approval before starting the next.** Fix feedback within the current phase and stop again.

At each stop, report:

- **Changed** — behavior, key file paths, and tuning decisions.
- **Verified offline** — exact commands, results, and remaining gaps. Label build and source checks **STATIC** and executed offline specs **SCRIPT-RUNTIME**.
- **Founder Studio check** — steps, expected result, and estimated time using the checklist below. Keep the check pending until the Founder verifies it.

## Phase 1 — Responsive steering, braking, and reversals

- Start in `Locomotion.luau`, `Controller.luau`, and `Tuning.luau`. Simplify ordinary planar movement so input has one predictable acceleration, steering, and braking response. Keep some weight at sprint speed. Remove the long release coast, the forced minimum sprint speed through reversals, and any automatic recovery steering that pulls ordinary travel away from held input.
- Let a full reversal brake through zero and push off in the new direction. Camera-relative input should steer cleanly during mouse turns. On clear, level ground, ordinary cuts, reversals, strafing, and quick camera turns should stay under player control without entering stumble or fall.
- Disconnect ordinary steering demand from stumble entry. Preserve a clear route for obstacle contact and genuine loss of ground to trigger recovery in Phase 3.
- Measure stop time and travel after releasing input from cruise speed. The audit measured **0.72 s and 4.6 studs at a walk**, and **0.98 s and 9.8 studs at a sprint**, before planar speed fell below 0.25 studs/s. Try **0.25 s at a walk** and **0.35 s at a sprint** as initial targets. Record the achieved times and distances. Update tests that explicitly require long rollout, a sprint speed floor, or a clear-floor sprint-cut stumble.

**Founder Studio check — 5 min.** Walk and sprint on clear floor, release input beside a landmark, then repeat with a 90° turn and a full reversal. Hold W and Shift while turning the camera quickly. You should be able to stop where you intended, change direction promptly, and steer without a wobble taking over.

**Stop and report.**

## Phase 2 — Smooth procedural gait

- Use actual body velocity and direction to drive cadence, stride length, and foot placement. Keep prompt first steps, distinct left and right foot contacts, and grounded feet fixed in place during stance.
- Give ordinary swings a stable landing target. Retarget when the landing becomes invalid or reach materially changes. Review the current quick-step path that can compress a swing to 50 ms during a cut. Keep that kind of emergency correction out of routine footwork.
- Smooth pelvis height through starts, stops, and cuts. Plan a shorter step or replant earlier when a leg is approaching its reach limit. The audit measured up to **0.85 studs of crouch** in a cut test. Check that the hips no longer dip abruptly to rescue ordinary steps. Preserve readable left/right stance and reliable foot placement on the crate.
- Add or update focused offline checks for starts, stopping, planted-foot slip, and alternating cuts. Keep the movement response approved in Phase 1.

**Founder Studio check — 7 min.** Run a figure eight around the crate at a walk and a sprint. Stop beside it, restart sideways, reverse, and walk across the top. Watch for feet that plant, swing, and lift cleanly. The hips should move smoothly, and the legs should stay distinct even during a tight turn.

**Stop and report.**

## Phase 3 — Keep stumbles for readable physical events

- Keep ordinary movement lean and arm follow-through as visual weight. Enter a recoverable stumble when a meaningful event disrupts support, such as a swing foot catching the crate at speed, a hard collision, or running out of reachable ground. A light scuff can react briefly without a stumble.
- After an event, use actual planted support and a reachable recovery step to decide whether the robot can stay up. A viable step should let the robot carry on without an automatic catch brake. If the event leaves no usable support and no step can land in time, preserve the current motion into the existing ragdoll. Keep Space recovery, obstacle clearance on get-up, and R reset.
- Make F3 identify the triggering event and whether the catch landed, was blocked, or had no reachable ground. Repeat the flat-ground probes and test a crate near pass, a recoverable clip, and a blocked catch or missing-ground case. Run `python tools/check.py` and update `HANDOFF.md` with measured results and pending Founder checks.

**Founder Studio check — 10 min.** Repeat the figure eight, stop, and reversal on clear floor. Then run past the crate cleanly, clip its edge at speed, and repeat with a route that leaves the catch foot blocked. A near pass should feel normal. A real clip should produce a readable recovery step, and a failed catch should carry into a fall. Verify Space get-up and R reset.

**Stop, report, and wait for final Founder approval before starting Pass 2.**
