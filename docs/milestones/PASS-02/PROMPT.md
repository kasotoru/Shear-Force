# Claude implementation prompt — Shear-Force Pass 2 — Sword and rock pickups and throwing

You are Claude Code, the implementation engineer for **Shear-Force**, a standalone Roblox arena game. ChatGPT provides the technical brief and independent review. The Founder owns product decisions, Studio interaction, playtest acceptance, and merge decisions.

**Implement Pass 2 only.** Deliver an inspectable on-disk project and offline evidence. Stop when the sword and rock can be picked up, aimed, thrown, and picked up again in the existing arena.

## 1. Objective

Extend the Pass 1 movement prototype with two reusable objects. The player should be able to jog past the crate, grab a sword or rock, aim a throw while moving, and see the object hit the crate or clear it according to the preview.

> Spot an item → move into reach → pick up → tap toss or charge and aim → impact and settle → retrieve.

The sword is a throwable pickup in this pass. Sword swings and combat damage come later.

## 2. Baseline and repository safety

- Use the dedicated checkout of `https://github.com/kasotoru/Shear-Force.git`. Inspect the remote, branch, HEAD, status, and relevant sources. Read `README.md`, `HANDOFF.md`, and this prompt.
- Start `claude/pass-02-pickups-throws` from the current `origin/claude/pass-01-movement`. The verified starting point is `25ae412`, which includes the persistent arena and client startup wait. Verify a later tip before basing work on it.
- The Founder confirmed that the arena and crate now show in Play. Carry forward the 80 × 80 arena, low crate, procedural feet, balance tuning, and reset behavior. Preserve local edits and avoid unrelated movement changes.
- Keep this prompt at `docs/milestones/PASS-02/PROMPT.md`. Report the resulting branch and delivery state. Push or open a draft PR only if the Founder has authorized remote delivery. Do not merge.

## 3. Binding Studio and Rojo workflow

**Edit on disk and keep Rojo on 34872. Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.**

- Use source-built primitive pickups in the existing arena. Use `rojo serve default.project.json --port 34872` when serving. Check the existing listener first. Preserve another project's process if it owns the port and report the conflict. Do not use a substitute port.
- If a Studio-only change is needed, provide **one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps**. Scope it to the separate Shear-Force place and make it safe to rerun. Leave execution to the Founder.
- Keep generated build artifacts in temporary or ignored paths. Do not save or publish a Studio place.

## 4. Prototype scope

1. **Two distinct pickups.** Spawn one readable graybox sword and one small rock on opposite sides of the running lane near the crate. Leave the established crate test route clear. Define stable item identities, spawn positions, and tunable throw properties in source. Give the rock a quick, light toss and the sword a heavier-looking release with visible end-over-end rotation. Use one pickup and flight pipeline for both.
2. **Pick up with E.** Use the center of the camera view to choose a nearby, settled item within reach and unobstructed by the crate or walls. Highlight only the current eligible target and show a small `E Pick up` hint. Resolve ties consistently. Pickups should work while moving. Carry one item in the right hand, tracking the existing arm pose. With a full hand, E leaves the held item in place. Falling drops the item and cancels any charge.
3. **Throw with G.** Tap and release for a quick toss. Hold to increase launch power up to a visible cap, then release exactly once. Mouse aim sets the direction and elevation. Launch from the held item's release point toward the center reticle's aim, with a clear fallback when the reticle points into open sky. Include a tunable share of the robot's current planar velocity in the launch. Held props must neither push the robot nor affect Pass 1 footing.
4. **Preview the actual throw.** Show a center reticle and a short dotted arc during charge. Use the same launch calculation, gravity, collision extent, and first-hit query for the preview and flight, including while sprinting. Stop the arc at the first floor, crate, or wall hit. If the crate blocks the throw at hand height, show the near impact instead of drawing through it. Reuse preview instances rather than creating parts every frame.
5. **Flight, impact, and retrieval.** Use time-based flight and swept collision so a fast throw cannot skip through the low crate or a wall. A small visual bounce or slide followed by a stable resting state is enough. Preview and actual first contact must agree for unchanged aim and release state. A settled item becomes eligible for pickup again wherever it comes to rest. Return an out-of-bounds item to its spawn without duplicating it.
6. **Keep one simulation owner.** Pass 1 is single-player and already drives movement with a client fixed step. Reuse that loop and the existing arena collision layout for this slice. Keep pickup state and trajectory math suitable for offline tests, and separate item visuals from collision. Use an explicit grounded, held, and in-flight lifecycle. Cancel a pending charge on focus loss or when `M` frees the mouse. `R` resets the robot and both pickups to their original state. Teardown must remove item views, preview, and bindings.
7. **Preserve controls.** Use the existing Input Action System and `Tuning.Bindings`. Keep WASD, mouse orbit, Left Shift, Space, R, F3, and M working as they do in Pass 1. The only new bindings are **E** and **G**.

Defer swinging, grabbing fighters, hit reactions, limb damage, armor, blocking, new weapon families, crate pickup, enemies, and multiplayer. The crate remains fixed. No inventory UI or default Roblox tool hotbar is needed.

## 5. Acceptance checks

| Scenario | Expected result |
|---|---|
| Walk between the sword and rock, including behind the crate | The eligible item is unambiguous. E cannot grab an item through the crate or add a second item to the hand. |
| Pick up the sword while jogging, then tap G | The sword follows the hand until release, leaves once, lands, and can be retrieved. |
| Aim one toss directly into the crate and lob another over it | The first arc ends at the near impact. The second clears the crate and lands on the far side. |
| Throw at full charge into a wall while sprinting | The preview reflects the moving launch, and the item hits the wall without tunneling. |
| Fall or press R while charging, then let go of G | A fall drops the held item and a reset restores both items. Releasing the canceled charge produces no throw. |
| Repeat the Pass 1 walk-over and sprint-trip routes | The original crate behavior and recovery controls still work. Loose and held pickups do not change the gait collision layout. |

## 6. Offline validation and handoff

- Reuse the pinned Rokit tools and the repo's offline checks. Run focused specs while working, then run `python tools/check.py` at handoff. Keep the Rojo wiring checks current if new scripts are added.
- Add targeted offline coverage for candidate reach and occlusion, charge clamping and cancellation, shared preview and flight first contact, swept crate impact, settled-item retrieval, and reset from held or in-flight state. Reuse the Pass 1 tests to guard the movement behavior.
- Record actual commands and results. Label source, Rojo, formatting, lint, and type evidence **STATIC**. Label offline executed specs **SCRIPT-RUNTIME**. Live aiming, readability, pickup feel, and preview fidelity remain **pending Founder verification**.
- Update `README.md` and `HANDOFF.md` with bindings, spawn locations, tuning paths, evidence, and the Founder checklist. Stop at Pass 2 for review before adding combat.
